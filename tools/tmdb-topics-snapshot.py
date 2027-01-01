#!/usr/bin/env python3
"""Rebuild Sources/MetadataKit/Resources/tmdb-topics.tsv, the topics search can suggest.

One line each: name, then TMDb keyword IDs. The topics MediaSearchVocabulary.swift
already knows come first, then the keywords of the most-voted titles, best known first.
Moods, credits-scene markers and words that are already genres are left out.

Usage: TMDB_BEARER_TOKEN=... tools/tmdb-topics-snapshot.py
"""
import collections
import concurrent.futures
import importlib.util
import pathlib
import re

ROOT = pathlib.Path(__file__).parent.parent
OUTPUT = ROOT / "Sources/MetadataKit/Resources/tmdb-topics.tsv"
VOCABULARY = ROOT / "Sources/FeatureSearchCore/MediaSearchVocabulary.swift"
PAGES = {"movie": 300, "tv": 150}
MINIMUM_TITLES = 5
# TMDb added its moods ("amused", "bewildered") as one block of keywords.
MOODS = range(325761, 325859)
HIDDEN = set("""
absurd|action|action thriller|adventure|aftercreditsstinger|aggressive|alternate ending|animation|anime|anime inspired
angry|anxious|archive footage|based on real person|bold|car|cheerful|comedy|complex|competitive|cosy crime|crime|critical|depressed|depressing
derogatory|didactic|direct|director|disapproving|disturbed|drama|dramatic|duringcreditsstinger|egotistical|exciting|family|fantasy
female protagonist|furious|heart warming|hilarious|history|horror|incredulous|inspirational|inflammatory|intense|joyous|music|mystery|nostalgic
objective|offbeat|original net animation (ona)|outtakes|peter sallis character|playful|porn actress|porn industry|porn star
pov (point of view)|psychological drama|reminiscent|riveting|romance|romantic|romantic drama|science fiction|sentimental|sequel
serious|shocking|simulated sex|sinister|strange|suspenseful|suspense thriller|tense|thriller|understated|versus|war|western
whimsical|witty|woman director
""".strip().replace("\n", "|").split("|"))
ACRONYMS = {"fbi", "cia", "nasa", "dc", "lgbt", "tv", "usa", "ufo", "dna", "nyc", "lapd", "nypd", "kgb", "mi6", "ii", "iii", "u.s.", "ptsd",
            "9/11", "nsa", "3d", "k-pop", "mma", "nba", "nfl", "ocd"}
SMALL = {"a", "an", "and", "at", "by", "for", "from", "in", "of", "on", "or", "the", "to", "with"}


def title(name):
    name = re.sub(r"\s*\([^)]*\)", "", name).replace("  ", " ").strip()
    words = name.split(" ")
    return " ".join(
        word.upper() if word in ACRONYMS
        else word if index and word in SMALL
        else re.sub(r"(^|[-/])(\w)", lambda m: m[1] + m[2].upper(), word)
        for index, word in enumerate(words)
    )


def collect():
    spec = importlib.util.spec_from_file_location("people", ROOT / "tools/tmdb-people-snapshot.py")
    people = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(people)
    pages = [(kind, page) for kind, count in PAGES.items() for page in range(1, count + 1)]
    count, score, names = collections.Counter(), collections.Counter(), {}
    with concurrent.futures.ThreadPoolExecutor(12) as pool:
        lists = pool.map(lambda p: people.get(f"discover/{p[0]}", sort_by="vote_count.desc", page=p[1]), pages)
        titles = {(kind, item["id"]): item["vote_count"] for (kind, _), page in zip(pages, lists) for item in page["results"]}
        for votes, found in zip(titles.values(), pool.map(lambda t: people.get(f"{t[0]}/{t[1]}/keywords"), titles)):
            for keyword in found.get("keywords") or found.get("results") or []:
                count[keyword["id"]] += 1
                score[keyword["id"]] += votes**0.5
                names[keyword["id"]] = keyword["name"]
    return [(names[keyword], keyword, count[keyword]) for keyword, _ in score.most_common()]


def write(keywords):
    topics = {}
    for ids, words in re.findall(r"topic\(\[([\d, ]+)\], \[(.*?)\]\)", VOCABULARY.read_text(encoding="utf-8")):
        topics[title(re.match(r'"(.*?)"', words)[1])] = ids.replace(" ", "")
    known = {name.lower() for name in topics}
    whole = {ids for ids in topics.values() if "," not in ids}
    for name, keyword, titles in keywords:
        if titles < MINIMUM_TITLES or keyword in MOODS or name in HIDDEN or str(keyword) in whole:
            continue
        if title(name).lower() in known:
            continue
        known.add(title(name).lower())
        topics[title(name)] = str(keyword)
    OUTPUT.write_text("".join(f"{name}\t{ids}\n" for name, ids in topics.items()), encoding="utf-8")
    print(f"{len(topics)} topics, {OUTPUT.stat().st_size} bytes")


if __name__ == "__main__":
    write(collect())
