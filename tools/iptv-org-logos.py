#!/usr/bin/env python3
"""Generate the small, offline-resolved iptv-org logo directory.

`--from DIR` reads api_channels.json, api_logos.json and a Wikidata SPARQL
snapshot. `--database DIR` takes the logos from a checkout of our iptv-org database
fork (https://github.com/moofone/database, data/logos.csv) instead of api_logos.json;
the fork adds the original Wikimedia Commons SVGs behind iptv-org's PNG thumbnails.
A Commons SVG wins over any raster: the app has Commons render it at the size it draws. With --refresh it fetches missing Wikidata claims in serial batches.
Raw API responses are cached under DIR; generated output is deterministic.
"""
import argparse
import csv
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

COUNTRIES = {"us": "Q30", "ca": "Q16", "gb": "Q145", "uk": "Q145"}
CLASSES = ("Q1616075", "Q2001305", "Q141683", "Q1762059", "Q5398426", "Q15265344")  # TV station/channel/network
UA = "Plozz IPTVOrgLogoSnapshot/1.0 (local deterministic metadata export)"
ENDPOINT = "https://query.wikidata.org/sparql"

def load(path):
    return json.loads(path.read_text(encoding="utf-8"))

def bindings(path):
    d = load(path)
    return d.get("results", {}).get("bindings", [])

def qid(value):
    m = re.search(r"Q[0-9]+$", value or "")
    return m.group(0) if m else None

def norm(s):
    return re.sub(r"[^a-z0-9]+", " ", (s or "").casefold()).strip()

def database_logos(checkout):
    """data/logos.csv from an iptv-org database checkout, in the api_logos.json shape."""
    rows = []
    with (checkout / "data" / "logos.csv").open(encoding="utf-8", newline="") as f:
        for r in csv.DictReader(f):
            rows.append(dict(
                channel=r["channel"], feed=r["feed"] or None, in_use=r["in_use"].strip().upper() == "TRUE",
                tags=[t for t in (r["tags"] or "").split(";") if t],
                width=int(float(r["width"] or 0)), height=int(float(r["height"] or 0)),
                format=r["format"] or None, url=r["url"],
            ))
    return rows

def fetch_batch(ids, cache):
    cache.mkdir(parents=True, exist_ok=True)
    name = "wikidata-claims-" + "-".join(ids[:2]) + ("-more" if len(ids) > 2 else "") + ".json"
    path = cache / name
    if path.exists(): return load(path)
    values = " ".join("wd:" + x for x in ids)
    query = f"""SELECT ?item ?tmdb ?logo ?class ?country WHERE {{ VALUES ?item {{ {values} }} OPTIONAL {{ ?item wdt:P4983 ?tmdb }} OPTIONAL {{ ?item wdt:P154 ?logo }} OPTIONAL {{ ?item wdt:P31 ?class }} OPTIONAL {{ ?item wdt:P17 ?country }} }}"""
    url = ENDPOINT + "?query=" + urllib.parse.quote(query)
    for attempt in range(6):
        req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "application/sparql+json"})
        try:
            with urllib.request.urlopen(req, timeout=90) as response:
                data = response.read()
                if response.status == 429:
                    time.sleep(int(response.headers.get("Retry-After", "60"))); continue
            parsed = json.loads(data)
            path.write_text(json.dumps(parsed, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
            return parsed
        except urllib.error.HTTPError as e:
            if e.code not in (429, 503): raise
            time.sleep(int(e.headers.get("Retry-After", "60")))
        except Exception:
            if attempt == 5: raise
            time.sleep(min(60, 5 * (attempt + 1)))
    raise RuntimeError("Wikidata retries exhausted")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--from", dest="source", type=Path, required=True, help="snapshot/cache directory")
    ap.add_argument("--database", type=Path, help="iptv-org database checkout (moofone/database) supplying data/logos.csv")
    ap.add_argument("--refresh", action="store_true", help="fetch Wikidata claims for qualified QIDs")
    ap.add_argument("--output", type=Path, default=Path("Sources/FeatureLiveTVCore/Resources/iptv-org-logos.json"))
    a = ap.parse_args(); root = a.source
    channels = load(root / "api_channels.json")
    logos = database_logos(a.database) if a.database else load(root / "api_logos.json")
    # Baseline snapshot may contain label/alias/logo/country. Keep only QIDs supported by
    # exact country-scoped names, or an exact website hostname on Wikidata.
    wd_path = next((p for p in sorted(root.glob("*wikidata*.json")) if "claims-" not in p.name), None)
    if wd_path is None: raise SystemExit("missing Wikidata snapshot in --from")
    rows = bindings(wd_path)
    name_index = {}
    for row in rows:
        ident = qid(row.get("item", {}).get("value"))
        country = qid(row.get("country", {}).get("value"))
        if not ident or not country: continue
        for field in ("itemLabel", "alt"):
            value = norm(row.get(field, {}).get("value"))
            if value: name_index.setdefault((country, value), set()).add(ident)
    logos_by_channel = {}
    for logo in logos:
        cid = logo.get("channel")
        if cid: logos_by_channel.setdefault(cid, []).append(logo)
    out = []
    for c in channels:
        cid = c.get("id", "")
        country = cid.rsplit(".", 1)[-1].lower()
        if country not in COUNTRIES: continue
        names = {norm(c.get("name"))} | {norm(x) for x in c.get("alt_names", [])}
        candidates = set()
        for name in names:
            candidates.update(name_index.get((COUNTRIES[country], name), set()))
        ident = next(iter(candidates)) if len(candidates) == 1 else None
        # A missing Wikidata link must not hide a verified iptv-org logo.
        best = {}
        for logo in logos_by_channel.get(cid, []):
            url = logo.get('url') or ''
            if not url.startswith('https://') or not logo.get('in_use'): continue
            width, height = logo.get('width') or 0, logo.get('height') or 0
            vector = url.startswith('https://upload.wikimedia.org/wikipedia/commons/') and url.lower().endswith('.svg')
            if not vector and (logo.get('format') != 'PNG' or (width < 702 and height < 248)): continue
            key = cid + ('@' + logo['feed'] if logo.get('feed') else '')
            score = (vector, width * height, url)
            if key not in best or score > best[key][0]:
                best[key] = score, dict(channelID=key, logoURL=url, width=width, height=height)
        for _, record in best.values():
            if ident: record['qid'] = ident
            out.append(record)
    if a.refresh:
        # Batch separately from qualification so unambiguous ID links only.
        ids = sorted({r["qid"] for r in out if "qid" in r})
        claims = {}
        for i in range(0, len(ids), 200):
            data = fetch_batch(ids[i:i+200], root)
            for b in data.get("results", {}).get("bindings", []):
                ident = qid(b.get("item", {}).get("value"))
                if ident: claims.setdefault(ident, []).append(b)
        for r in out:
            options = claims.get(r.get("qid"), [])
            classes = {qid(x.get("class", {}).get("value")) for x in options}
            country_qid = COUNTRIES[r["channelID"].split("@")[0].rsplit(".", 1)[-1].lower()]
            countries = {qid(x.get("country", {}).get("value")) for x in options}
            if not classes.intersection(CLASSES) or countries and country_qid not in countries:
                continue
            network = sorted({int(x["tmdb"]["value"]) for x in options if x.get("tmdb", {}).get("value", "").isdigit()})
            commons = sorted({x["logo"]["value"].rsplit("/", 1)[-1].replace("_", " ") for x in options if x.get("logo", {}).get("value")})
            r["tmdbNetworkID"] = network[0] if len(network) == 1 else None
            r["commonsFile"] = urllib.parse.unquote(commons[0]) if len(commons) == 1 else None
    out.sort(key=lambda x: x["channelID"])
    a.output.parent.mkdir(parents=True, exist_ok=True)
    a.output.write_text(json.dumps(out, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
    print(f"records={len(out)} bytes={a.output.stat().st_size} output={a.output}")

if __name__ == "__main__": main()
