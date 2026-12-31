"""Radnje bez zvaničnog cenovnika (apoteke, diskonti pića, pekare, mali marketi, brza hrana…) -> data/stores_other.json.

Aplikacija ih crta na mapi bez cena. Vrsta radnje je jedna od KINDS; radnja bez imena dobija ime vrste u aplikaciji.
"""
from __future__ import annotations

import math
import re
from collections import defaultdict

from .text import fold

# OSM oznaka -> vrsta u aplikaciji
KINDS = {
    "pharmacy": "apoteka", "fast_food": "brza_hrana",
    "beverages": "pice", "alcohol": "pice", "wine": "pice", "water": "pice",
    "supermarket": "market", "convenience": "market", "general": "market", "grocery": "market", "wholesale": "market",
    "department_store": "market", "variety_store": "market", "frozen_food": "market", "kiosk": "kiosk",
    "bakery": "pekara", "pastry": "pekara", "confectionery": "pekara",
    "butcher": "mesara", "seafood": "mesara",
    "greengrocer": "voce", "farm": "voce", "dairy": "voce", "cheese": "voce", "deli": "voce", "health_food": "voce",
    "chemist": "drogerija", "cosmetics": "drogerija", "perfumery": "drogerija", "baby_goods": "drogerija",
    "electronics": "tehnika", "computer": "tehnika", "mobile_phone": "tehnika", "appliance": "tehnika",
    "doityourself": "kuca", "hardware": "kuca", "pet": "kuca",
}
AMENITY = ("pharmacy", "fast_food")  # u OSM-u su amenity, ostalo je shop
SHOP_TAGS = "|".join(sorted(k for k in KINDS if k not in AMENITY))


# ime radnje kaže više od oznake na mapi: „Diskont pića Bor“ je u OSM-u često obična prodavnica (convenience)
_NAME_KIND = [(k, re.compile(rx)) for k, rx in (
    ("kuca", r"\bpoljo|veterin|\bvet\b|\bpet ?shop"),
    ("pice", r"(diskont|podrum|prodavnica|prodaja|centar|kuca) (alkoholnih |bezalkoholnih )?(pica|piva|vina)\b|vinotek|\b(wine|beer|liquor) ?(shop|store)"),
    ("apoteka", r"\bapotek"),
    ("drogerija", r"\bdrogerij|\bparfimerij"),
    ("pekara", r"\bpekar(a|e|ica|nica)?\b|\bposlasticar"),
    ("mesara", r"\bmesar(a|e|ica|nica)?\b|\bmesnic"),
    ("voce", r"\bpiljar|voce i povrce"),
    ("brza_hrana", r"\brostilj|cevap|burger|\bg[iy]ros|\bpizz|\bpicerij|pljeskav|\bpecenjar|\bpalacink|fast ?food|brza hrana"),
)]


def kind_of(name: str, default: str | None = None) -> str | None:
    """Vrsta radnje po imenu; kad ime ništa ne kaže, važi [default] iz izvora."""
    n = fold(name)
    return next((k for k, rx in _NAME_KIND if rx.search(n)), default)


def dist_m(a, b, c, d) -> float:
    return math.hypot((a - c) * 111_200, (b - d) * 111_200 * math.cos(math.radians(a)))


class Near:
    """Pretraga po mreži od ~1 km, da se 13.000 radnji ne poredi svaka sa svakom."""

    def __init__(self, items=()):
        self.g = defaultdict(list)
        for s in items:
            self.add(s)

    def add(self, s):
        self.g[int(s["lat"] * 100), int(s["lon"] * 100)].append(s)

    def within(self, lat, lon, m):
        for i in (-1, 0, 1):
            for j in (-1, 0, 1):
                for s in self.g.get((int(lat * 100) + i, int(lon * 100) + j), ()):
                    if dist_m(lat, lon, s["lat"], s["lon"]) <= m:
                        yield s


_GENERIC = set("apoteka apoteke zu au market supermarket minimarket mini prodavnica radnja str sztr sur doo diskont pica podrum "
               "pekara mesara butik shop store the drogerija kiosk trafika i dr centar farm pharm pharmacy "
               "rostilj grill gril fast food brza hrana pizza pizzeria picerija pecenjara burger cafe caffe kod".split())


def words(name: str) -> set[str]:
    """Reči po kojima se prepoznaje ista radnja; „Filly“ i „Fili“, „Belladonna“ i „Beladona“ su iste."""
    w = {x for x in re.findall(r"[a-z0-9]+", fold(name)) if len(x) > 1 and x not in _GENERIC}
    return {re.sub(r"([a-z])\1", r"\1", x.replace("y", "i")) for x in w}


def same_shop(a: dict, b: dict, meters: float) -> bool:
    """Ista radnja iz dva izvora: skoro ista tačka i ista vrsta, ili u blizini i zajednička reč iz imena."""
    if meters <= 30 and a.get("kind") == b.get("kind"):
        return True
    return meters <= 250 and bool(words(a["name"]) & words(b["name"]))


def from_osm(elements: list[dict], used: set[str]) -> list[dict]:
    """[used] = osm_id radnji koje su već pripisane lancu sa cenovnikom."""
    from .stores_osm import address
    out, near = [], Near()
    for e in elements:
        t = e.get("tags", {})
        oid = f"{e['type'][0]}{e['id']}"
        kind = KINDS.get(t["amenity"] if t.get("amenity") in AMENITY else t.get("shop", ""))
        lat = e.get("lat") or e.get("center", {}).get("lat")
        lon = e.get("lon") or e.get("center", {}).get("lon")
        name = (t.get("name:sr-Latn") or t.get("name") or t.get("brand") or "").strip()
        # bezimen kiosk ne pomaže nikome; bezimena apoteka ili pekara pomaže
        if oid in used or not kind or lat is None or lon is None or (not name and kind in ("kiosk", "brza_hrana")):
            continue
        s = {"kind": kind_of(name, kind), "name": name, "address": address(t), "city": t.get("addr:city", ""),
             "lat": round(lat, 6), "lon": round(lon, 6)}
        # ista radnja ucrtana i kao tačka i kao zgrada
        if any(o["kind"] == s["kind"] and o["name"] == name for o in near.within(lat, lon, 40)):
            continue
        near.add(s)
        out.append(s)
    return sort(out)


def sort(items):
    return sorted(items, key=lambda s: (s["lat"], s["lon"], s["name"]))
