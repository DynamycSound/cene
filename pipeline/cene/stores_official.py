"""Radnje sa zvaničnih spiskova -> dopunjuju data/stores.json i data/stores_other.json.

OSM ume da kasni ili da radnju vodi pod drugim imenom (Proleter u Čačku je u OSM-u „LM“):
- za lance koji na svom sajtu objavljuju spisak radnji važi njihov spisak;
- sve privatne apoteke sa adresama su na spisku RFZO-a;
- data/stores_extra.json su radnje kojih nema ni na jednom spisku, dodate ručno (vrsta, ime, adresa, mesto).
Mesto na mapi se određuje po adresi (geocode.py), jer mape na sajtovima lanaca umeju da promaše i po 3 km.
"""
from __future__ import annotations

import argparse
import html
import json
import re
import sys
from pathlib import Path

from . import pharmacies
from .geocode import Geocoder
from .http import HttpError, get_bytes
from .ingest_gov import known_chains
from .stores_osm import _matcher, match_chain, overpass
from .stores_other import KINDS, Near, dist_m, sort, words
from .text import fold

PROLETER_URL = "https://mojproleter.rs/prodajna-mesta/"

_ITEM = re.compile(r'class="elementor-accordion-title"[^>]*>(?P<title>[^<]+)</a>')
_ADDR = re.compile(r"Adresa:\s*(?P<a>[^<]+)")
# Google Maps embed: ...!1d<širina prikaza u m>!2d<lon>!3d<lat>...
_COORD = re.compile(r'(?:data-lazy-src|src)="https://www\.google\.com/maps/embed\?pb=[^"]*?(?:!1d(?P<w>\d+(?:\.\d+)?))?'
                    r'!2d(?P<lon>-?\d+\.\d+)!3d(?P<lat>-?\d+\.\d+)')


def embed_point(m: re.Match) -> tuple[float, float]:
    """Embed nosi SREDINU prikaza, a kod krupnog prikaza je radnja istočno od nje (levo je bio panel sa podacima)."""
    w = float(m["w"] or 0)
    shift = .0023 if 2000 < w < 4000 else .00115 if 1000 < w <= 2000 else 0
    return round(float(m["lat"]), 6), round(float(m["lon"]) + shift, 6)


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
        lat, lon = embed_point(c)
        out.append({
            "chain": "proleter", "format": None,
            "name": f"Proleter {num.replace('Prodavnica', 'prodavnica').strip()}",
            "address": html.unescape(a.group("a")).strip() if a else "",
            "city": city.strip(), "lat": lat, "lon": lon, "osm_id": None,
        })
    return out


ADAPTERS = {"proleter": (PROLETER_URL, parse_proleter)}


# ime pod kojim OSM vodi radnju lanca, pa bi na mapi bila dva puta
ALIASES = {"proleter": re.compile(r"^(lm|metalac|proleter)\b")}


def drop_aliases(others: list[dict], slug: str, official: list[dict]) -> list[dict]:
    near = Near(official)
    return [o for o in others if not (ALIASES[slug].search(fold(o["name"])) and any(near.within(o["lat"], o["lon"], 150)))]


def merge(stores: list[dict], slug: str, official: list[dict]) -> list[dict]:
    return by_chain([s for s in stores if s["chain"] != slug] + official)


def by_chain(stores: list[dict]) -> list[dict]:
    return sorted(stores, key=lambda s: (s["chain"], s["city"], s["name"]))


def place_by_address(official: list[dict], geo: Geocoder) -> int:
    """Pomeri radnje na kućni broj iz adrese; gde adresa nije nađena, ostaje mapa sa sajta."""
    geo.resolve([(s["city"], s["address"], (s["lat"], s["lon"])) for s in official])
    moved = 0
    for s in official:
        p = geo.get(s["city"], s["address"])
        if p and dist_m(*p, s["lat"], s["lon"]) < 8000:
            s["lat"], s["lon"] = p
            moved += 1
    return moved


def add_pharmacies(items: list[dict], stores: list[dict], others: list[dict], geo: Geocoder, chain_of) -> tuple[int, int, int]:
    """Vrati (dodato radnji lanaca, dodato ostalih, bez nađene adrese). Apoteka koju OSM već ima ostaje na mestu iz OSM-a."""
    geo.resolve([(p["city"], p["address"], None) for p in items])
    near, chain_near = Near(o for o in others if o["kind"] == "apoteka"), Near(stores)
    n_c = n_o = miss = 0
    for p in items:
        pt = geo.get(p["city"], p["address"])
        if not pt:
            miss += 1
            continue
        lat, lon = pt
        base = {"name": p["name"], "address": p["address"], "city": p["city"], "lat": lat, "lon": lon}
        slug = chain_of({"name": re.sub(r"^Apoteka ", "", p["name"])})
        if slug:
            if not any(s["chain"] == slug for s in chain_near.within(lat, lon, 300)):
                s = {"chain": slug, "format": None, **base, "osm_id": None}
                stores.append(s)
                chain_near.add(s)
                n_c += 1
            continue
        close = sorted(near.within(lat, lon, 300), key=lambda o: dist_m(lat, lon, o["lat"], o["lon"]))
        if any(words(o["name"]) & words(p["name"]) for o in close):
            continue
        blank = next((o for o in close if not words(o["name"]) and dist_m(lat, lon, o["lat"], o["lon"]) < 120), None)
        if blank:  # u OSM-u je samo „Apoteka“
            blank.update(name=p["name"], address=p["address"], city=p["city"])
            continue
        s = {"kind": "apoteka", **base}
        others.append(s)
        near.add(s)
        n_o += 1
    return n_c, n_o, miss


def add_extra(items: list[dict], others: list[dict], geo: Geocoder) -> int:
    geo.resolve([(s["city"], s["address"], None) for s in items if "lat" not in s])
    near, n = Near(others), 0
    for s in items:
        if s["kind"] not in KINDS.values():
            raise ValueError(f"stores_extra.json: nepoznata vrsta „{s['kind']}“ ({s['name']})")
        pt = (s["lat"], s["lon"]) if "lat" in s else geo.get(s["city"], s["address"])
        if not pt:
            print(f"  stores_extra: adresa nije nađena: {s['name']}, {s['address']}, {s['city']}", file=sys.stderr)
            continue
        if any(words(o["name"]) & words(s["name"]) for o in near.within(*pt, 300)):
            continue  # u međuvremenu ucrtana u OSM
        others.append({k: s[k] for k in ("kind", "name", "address", "city")} | {"lat": pt[0], "lon": pt[1]})
        n += 1
    return n


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("-s", "--stores", default="data/stores.json")
    ap.add_argument("--others", default="data/stores_other.json")
    ap.add_argument("--extra", default="data/stores_extra.json")
    ap.add_argument("--geocode", default="data/geocode.json")
    ap.add_argument("--sources", default="data/sources.json")
    ap.add_argument("--pharmacies", default="data/pharmacies.json", help="poslednji spisak RFZO-a, za kad sajt ne radi")
    ap.add_argument("--chains", default="data/chains.json")
    a = ap.parse_args(argv)
    read = lambda p: json.loads(Path(p).read_text("utf-8")) if Path(p).exists() else []
    stores, others = read(a.stores), read(a.others)
    geo = Geocoder(Path(a.geocode), overpass)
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
        try:
            moved = place_by_address(official, geo)
        except RuntimeError as e:
            print(f"  {slug}: adrese nisu proverene: {e}", file=sys.stderr)
            moved = 0
        stores = merge(stores, slug, official)
        others = drop_aliases(others, slug, official)
        print(f"  {slug}: {before} radnji iz OSM-a -> {len(official)} sa zvaničnog spiska ({moved} po adresi)", file=sys.stderr)

    matcher = _matcher(known_chains(Path(a.chains), Path(a.sources)))
    saved = Path(a.pharmacies)
    try:
        try:
            items = pharmacies.fetch()
            saved.write_text(json.dumps(items, ensure_ascii=False, indent=0), "utf-8")
        except (HttpError, ValueError, KeyError) as e:  # bez spiska bi sa mape nestalo preko hiljadu apoteka
            if not saved.exists():
                raise
            print(f"  apoteke (RFZO): {e}; važi prošli spisak", file=sys.stderr)
            failed.append("apoteke")
            items = read(saved)
        c, o, miss = add_pharmacies(items, stores, others, geo, lambda t: match_chain(t, matcher))
        print(f"  apoteke: {len(items)} na spisku RFZO-a, dodato {o} i {c} iz lanaca, {miss} bez nađene adrese", file=sys.stderr)
    except (HttpError, ValueError, KeyError, RuntimeError) as e:
        print(f"  apoteke (RFZO): {e}", file=sys.stderr)
        failed.append("apoteke")
    try:
        print(f"  ručno dodato: {add_extra(read(a.extra), others, geo)}", file=sys.stderr)
    except RuntimeError as e:
        print(f"  stores_extra: {e}", file=sys.stderr)
        failed.append("stores_extra")

    Path(a.stores).write_text(json.dumps(by_chain(stores), ensure_ascii=False, indent=0), "utf-8")
    Path(a.others).write_text(json.dumps(sort(others), ensure_ascii=False, indent=0), "utf-8")
    if failed:
        sys.exit("zvanični spiskovi nisu preuzeti: " + ", ".join(failed))


if __name__ == "__main__":
    main()
