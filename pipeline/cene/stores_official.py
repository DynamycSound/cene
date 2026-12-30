"""Radnje sa zvaničnih spiskova lanaca -> zamenjuju radnje tog lanca u data/stores.json.

OSM ume da kasni ili da radnju vodi pod drugim imenom (Proleter u Čačku je u OSM-u „LM“), pa za lance koji
na svom sajtu objavljuju spisak radnji sa mapom važi njihov spisak.
"""
from __future__ import annotations

import argparse
import html
import json
import re
import sys
from pathlib import Path

from .http import HttpError, get_bytes

PROLETER_URL = "https://mojproleter.rs/prodajna-mesta/"

_ITEM = re.compile(r'class="elementor-accordion-title"[^>]*>(?P<title>[^<]+)</a>')
_ADDR = re.compile(r"Adresa:\s*(?P<a>[^<]+)")
# Google Maps embed: ...!2d<lon>!3d<lat>...
_COORD = re.compile(r'(?:data-lazy-src|src)="https://www\.google\.com/maps/embed\?pb=[^"]*?!2d(?P<lon>-?\d+\.\d+)!3d(?P<lat>-?\d+\.\d+)')


def parse_proleter(page: str) -> list[dict]:
    """Stranica „Prodajna mesta“: harmonika sa naslovom „Prodavnica br. 97 - Čačak“, adresom i Google mapom."""
    items = list(_ITEM.finditer(page))
    out = []
    for i, m in enumerate(items):
        body = page[m.end(): items[i + 1].start() if i + 1 < len(items) else len(page)]
        title = html.unescape(m.group("title")).strip()
        c = _COORD.search(body)
        if not c:
            print(f"  proleter: bez koordinata: {title}", file=sys.stderr)
            continue
        a = _ADDR.search(body)
        num, _, city = title.partition(" - ")
        out.append({
            "chain": "proleter", "format": None,
            "name": f"Proleter {num.replace('Prodavnica', 'prodavnica').strip()}",
            "address": html.unescape(a.group("a")).strip() if a else "",
            "city": city.strip(),
            "lat": round(float(c.group("lat")), 6), "lon": round(float(c.group("lon")), 6),
            "osm_id": None,
        })
    return out


ADAPTERS = {"proleter": (PROLETER_URL, parse_proleter)}


def merge(stores: list[dict], slug: str, official: list[dict]) -> list[dict]:
    out = [s for s in stores if s["chain"] != slug] + official
    out.sort(key=lambda s: (s["chain"], s["city"], s["name"]))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("-s", "--stores", default="data/stores.json")
    a = ap.parse_args(argv)
    path = Path(a.stores)
    stores = json.loads(path.read_text("utf-8"))
    failed = []
    for slug, (url, parse) in ADAPTERS.items():
        try:
            official = parse(get_bytes(url).decode("utf-8"))
        except (HttpError, UnicodeDecodeError) as e:  # jedan lanac ne obara ostale; greška ide u log i izlazni kod
            print(f"  {slug}: {url}: {e}", file=sys.stderr)
            failed.append(slug)
            continue
        before = sum(s["chain"] == slug for s in stores)
        if len(official) < 5:
            print(f"  {slug}: samo {len(official)} radnji na {url} – stranica se verovatno promenila", file=sys.stderr)
            failed.append(slug)
            continue
        stores = merge(stores, slug, official)
        print(f"  {slug}: {before} radnji iz OSM-a -> {len(official)} sa zvaničnog spiska", file=sys.stderr)
    path.write_text(json.dumps(stores, ensure_ascii=False, indent=0), "utf-8")
    if failed:
        sys.exit("zvanični spiskovi nisu preuzeti: " + ", ".join(failed))


if __name__ == "__main__":
    main()
