#!/usr/bin/env python3
"""Rebuild Sources/MetadataKit/Resources/tmdb-people.tsv, the names search can correct.

TMDb finds nobody for a misheard name ("robert dinero"), so the app carries the people
billed in, or directing, the most-voted titles. One line each: name, TMDb ID, and "d"
for those who mostly direct, best known first.

Usage: TMDB_BEARER_TOKEN=... tools/tmdb-people-snapshot.py
"""
import collections
import concurrent.futures
import json
import os
import pathlib
import time
import urllib.parse
import urllib.request

COUNT = 4000
PAGES = {"movie": 150, "tv": 50}
OUTPUT = pathlib.Path(__file__).parent.parent / "Sources/MetadataKit/Resources/tmdb-people.tsv"
TOKEN = os.environ["TMDB_BEARER_TOKEN"]


def get(path, **query):
    request = urllib.request.Request(
        f"https://api.themoviedb.org/3/{path}?{urllib.parse.urlencode(query)}",
        headers={"Authorization": f"Bearer {TOKEN}"},
    )
    for attempt in range(5):
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                return json.load(response)
        except OSError:
            time.sleep(1 + attempt)
    raise SystemExit(f"TMDb did not answer {path}")


def main():
    pages = [(kind, page) for kind, count in PAGES.items() for page in range(1, count + 1)]
    cast, directing, names = collections.Counter(), collections.Counter(), {}
    with concurrent.futures.ThreadPoolExecutor(12) as pool:
        lists = pool.map(lambda p: get(f"discover/{p[0]}", sort_by="vote_count.desc", page=p[1]), pages)
        titles = {(kind, title["id"]): title["vote_count"] for (kind, _), page in zip(pages, lists) for title in page["results"]}
        credits = pool.map(lambda t: get(f"{t[0]}/{t[1]}/{'credits' if t[0] == 'movie' else 'aggregate_credits'}"), titles)
        for votes, credit in zip(titles.values(), credits):
            for person in credit["cast"][:8]:
                cast[person["id"]] += votes**0.5 / (1 + person["order"] / 4)
                names[person["id"]] = person["name"]
            for person in credit["crew"]:
                if person.get("job") == "Director":
                    directing[person["id"]] += votes**0.5
                    names[person["id"]] = person["name"]
    lines = [
        "\t".join([names[person], str(person)] + (["d"] if directing[person] > 3 * cast[person] else []))
        for person, _ in (cast + directing).most_common(COUNT)
    ]
    OUTPUT.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"{len(lines)} people from {len(titles)} titles, {OUTPUT.stat().st_size} bytes")


if __name__ == "__main__":
    main()
