#!/usr/bin/env python3
"""Regenerate the bundled Live TV channel logo index.

Reads the iptv-org channel database (https://github.com/iptv-org/database,
Unlicense) and writes one row per channel that has a usable logo:

    id <TAB> country <TAB> name <TAB> alternate names (US-separated) <TAB> logo URL

The file is raw-DEFLATE compressed. It contains no images: the app fetches a
logo from its URL only when a channel needs one.

    tools/build-channel-logo-library.py [--channels FILE] [--logos FILE]
"""
import argparse
import json
import sys
import urllib.request
import zlib
from pathlib import Path

API = "https://iptv-org.github.io/api/"
OUTPUT = Path(__file__).resolve().parent.parent / "Sources/FeatureLiveTVCore/Resources/ChannelLogoLibrary.bin"
# Formats the app can decode at run time, best first.
FORMATS = {"PNG": 0, "WebP": 1, "JPEG": 2}


def load(path, name):
    if path:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    with urllib.request.urlopen(API + name, timeout=120) as response:
        return json.load(response)


def clean(text):
    return " ".join(str(text).replace("\x1f", " ").split())


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--channels", help="a saved channels.json instead of downloading it")
    parser.add_argument("--logos", help="a saved logos.json instead of downloading it")
    arguments = parser.parse_args()

    best = {}
    for logo in load(arguments.logos, "logos.json"):
        url = logo.get("url") or ""
        if logo.get("format") not in FORMATS or not url.startswith("https://") or any(c.isspace() for c in url):
            continue
        # The channel's own logo before a feed's, one in use before a retired one,
        # then the preferred format and the larger image.
        rank = (logo.get("feed") is not None, not logo.get("in_use"), FORMATS[logo["format"]], -(logo.get("width") or 0))
        if logo["channel"] not in best or rank < best[logo["channel"]][0]:
            best[logo["channel"]] = (rank, url)

    rows = []
    for channel in load(arguments.channels, "channels.json"):
        if channel.get("closed") or channel.get("is_nsfw") or channel["id"] not in best:
            continue
        names = "\x1f".join(clean(name) for name in channel.get("alt_names") or [])
        rows.append("\t".join([channel["id"], channel["country"], clean(channel["name"]), names, best[channel["id"]][1]]))
    rows.sort()
    if len(rows) < 10_000:
        sys.exit(f"refusing to write {len(rows)} rows: the source data looks incomplete")

    deflate = zlib.compressobj(9, zlib.DEFLATED, -15)
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_bytes(deflate.compress("\n".join(rows).encode("utf-8")) + deflate.flush())
    print(f"{len(rows)} channels, {OUTPUT.stat().st_size} bytes -> {OUTPUT}")


if __name__ == "__main__":
    main()
