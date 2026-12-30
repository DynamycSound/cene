"""Adresa („Bulevar Tanaska Rajića 5“, Čačak) -> koordinate, po kućnim brojevima iz OpenStreetMap-a.

Kućni brojevi u OSM-u su iz državnog adresnog registra, pa su tačniji od mapa koje lanci stave na svoj sajt.
Nađene adrese se pamte u data/geocode.json i ne traže se ponovo; za nove se skinu adrese tog mesta (Overpass).
"""
from __future__ import annotations

import json
import re
import statistics
import sys
from collections import defaultdict
from difflib import SequenceMatcher
from functools import lru_cache
from pathlib import Path

from .stores_other import dist_m
from .text import fold

PLACES_QUERY = """[out:json][timeout:180];area["ISO3166-1"="RS"][admin_level=2]->.rs;
node["place"~"^(city|town|village|suburb|hamlet|neighbourhood)$"]["name"](area.rs);out;"""
RADIUS = {"city": 9000, "town": 6000, "suburb": 4000, "village": 3500, "neighbourhood": 2000, "hamlet": 2000}
BIG = {"beograd": 22000}
_RANK = ["city", "town", "village", "suburb", "hamlet", "neighbourhood"]
_CUT = re.compile(r",|\blok(al)?\b|\blamela\b|\btc\b|\btrzni\b|\bposlovni\b|\bulaz\b|\bsprat\b|\(")
_NOISE = {"ulica", "ul", "broj", "br", "bb", "i", "brpj"}
_ROMAN = {"i": "prvog", "1": "prvog", "ii": "drugog", "2": "drugog"}


def split_address(text: str) -> tuple[list[str], int | None, str]:
    """„Bulevar dr Zorana Đinđića broj 44a, lokal 27“ -> (reči ulice, 44, "a"); bez broja (bb) -> None."""
    t = fold(text or "").replace("\xa0", " ").strip()
    t = _CUT.split(t)[0]
    m = None
    for x in re.finditer(r"(?<![\d/\-])(\d+)\s*[/\-]?\s*([a-z]?)(?![a-z])", t):
        # broj je kućni tek kad ispred njega postoji ime ulice („7. jula 1“, „8. mart 5“)
        if re.search(r"[a-z]{3,}", re.sub(r"\bbroj\b|\bulica\b", "", t[:x.start()])) and t[x.end():x.end() + 1] != ".":
            m = x
    street, num, suffix = (t[:m.start()], int(m[1]), m[2]) if m else (t, None, "")
    return street_words(street), num, suffix


def street_words(street: str) -> list[str]:
    w = [x for x in re.findall(r"[a-z]+|\d+", fold(street))]
    # „Kralja Petra I“ = „Краља Петра Првог“
    w = [_ROMAN[x] if i and x in _ROMAN and w[i - 1] in ("petra", "aleksandra", "milana") else x for i, x in enumerate(w)]
    w = ["bulevar" if x == "bul" else "doktora" if x == "dr" else x for x in w]
    return [x for x in w if x not in _NOISE]


@lru_cache(maxsize=None)
def _same_word(a: str, b: str) -> bool:
    if a == b or (len(a) <= 2 or len(b) <= 2) and a[0] == b[0] and not (a + b).isdigit():
        return True
    if min(len(a), len(b)) <= 3 or a[0] != b[0] or abs(len(a) - len(b)) > 4:
        return False
    return SequenceMatcher(None, a, b).ratio() >= .82


def street_score(a: list[str], b: list[str]) -> float:
    """0..1; poslednja reč (prezime) mora da se poklopi, inače su to različite ulice."""
    if not a or not b or not _same_word(a[-1], b[-1]) or min(len(a[-1]), len(b[-1])) < 3:
        return 0
    hit = sum(any(_same_word(x, y) for y in b) for x in a)
    back = sum(any(_same_word(x, y) for y in a) for x in b)
    exact = len(set(a) & set(b))
    return (hit + back) / (len(a) + len(b)) + .01 * exact


class Town:
    """Sve adrese jednog mesta."""

    def __init__(self, rows, center: tuple[float, float], radius: float):
        self.center, self.core = center, radius * .45
        self.streets: dict[str, list] = defaultdict(list)
        for street, num, lat, lon in rows:
            m = re.match(r"\s*(\d+)\W*([a-z]?)", fold(num))
            if m:
                self.streets[street].append((int(m[1]), m[2], lat, lon))
        self.words = {s: street_words(s) for s in self.streets}

    def find(self, text: str, rough: bool = False) -> tuple[float, float] | None:
        """[rough] = dovoljna je ista ulica u blizini: broj koga nema u registru (82, a ulica ide do 60) ili „bb“ u dužoj ulici."""
        want, num, suf = split_address(text)
        scored = sorted(((street_score(want, w), s) for s, w in self.words.items()), reverse=True)
        scored = [x for x in scored if x[0] >= .5]
        if not scored:
            return None
        best = scored[0][0]
        if best < .75 and len(scored) > 1 and scored[1][0] > best - .1 and self.words[scored[1][1]] != self.words[scored[0][1]]:
            return None  # „Obilićeva“ može biti dve ulice; bolje bez tačke nego na pogrešnoj
        pts = [p for s, w in scored if s > best - .02 for p in self.streets[w]]
        if num is None:
            lat, lon = statistics.median(p[2] for p in pts), statistics.median(p[3] for p in pts)
            # bez broja (bb) samo u kratkoj ulici, da greška ne pređe par stotina metara
            return (lat, lon) if max(dist_m(lat, lon, p[2], p[3]) for p in pts) <= (1200 if rough else 300) else None
        same = [p for p in pts if p[0] == num]
        same = [p for p in same if p[1] == suf] or sorted(same, key=lambda p: p[1])[:1]
        if not same:
            near = sorted(pts, key=lambda p: (abs(p[0] - num) + (p[0] - num) % 2 * .5, p[1]))[0]
            if abs(near[0] - num) > (60 if rough else 6):
                return None
            same = [near]
        spread = lambda ps: any(dist_m(ps[0][2], ps[0][3], p[2], p[3]) > 400 for p in ps)
        if spread(same):
            # ista ulica i broj u dva naselja: važi ona u samom gradu, a kad su obe tu, bolje bez tačke
            same = [p for p in same if dist_m(*self.center, p[2], p[3]) <= self.core]
            if not same or spread(same):
                return None
        return same[0][2], same[0][3]


class Geocoder:
    def __init__(self, cache: Path, overpass):
        self.path, self.overpass = cache, overpass
        self.cache: dict[str, list | None] = json.loads(cache.read_text("utf-8")) if cache.exists() else {}
        self._places = None

    @staticmethod
    def key(city: str, address: str) -> str:
        return re.sub(r"\s+", " ", f"{city.strip()}|{address.strip()}")

    def places(self):
        if self._places is None:
            self._places = defaultdict(list)
            for e in json.loads(self.overpass(PLACES_QUERY))["elements"]:
                t = e["tags"]
                for n in {fold(t["name"]), fold(t.get("name:sr-Latn", t["name"])), fold(t.get("alt_name", t["name"]))}:
                    self._places[n].append((_RANK.index(t["place"]), e["lat"], e["lon"], t["place"]))
            for v in self._places.values():
                v.sort()
        return self._places

    def place(self, city: str, address: str, hint=None):
        """Najuže poznato mesto iz kolone „mesto“ i nastavka adrese: „Beograd, Borča“ -> Borča, „…, Futog“ -> Futog.

        Istih imena ima više, pa se bira bliže [hint]-u ili većem mestu iz iste adrese.
        """
        parts = re.split(r"[,()]|\s-\s", fold(city)) + fold(address).split(",")[1:]
        found = {n: self.places()[n] for n in (x.strip(" .") for x in parts) if n in self.places()}
        if not found:
            return None
        if not hint:
            name, best = min(found.items(), key=lambda f: f[1][0][0])
            if best[0][0] > 0 and sum(p[0] == best[0][0] for p in best) > 1:
                return None
            hint = best[0][1:3]
        near = {n: min(v, key=lambda p: dist_m(*hint, p[1], p[2])) for n, v in found.items()}
        near = {n: p for n, p in near.items() if dist_m(*hint, p[1], p[2]) < 40_000}
        return max(near.items(), key=lambda f: f[1][0], default=None)

    def center(self, city: str, hint=None) -> tuple[float, float] | None:
        pl = self.place(city, "", hint) if city else None
        return pl[1][1:3] if pl else None

    def resolve(self, items: list[tuple[str, str, tuple | None]], rough: bool = False):
        """Popuni keš za (mesto, adresa, približne koordinate ili None). Pali Overpass ne obara ostala mesta.

        [rough] = kad tačan broj nije nađen, zapamti pod „~“ i mesto u istoj ulici (vidi get_rough).
        """
        groups = defaultdict(list)
        for city, addr, hint in items:
            k = self.key(city, addr)
            if not addr.strip() or k in self.cache and (not rough or self.cache[k] or "~" + k in self.cache):
                continue
            pl = self.place(city, addr, hint)
            if pl:
                groups[pl].append((k, addr))
            else:
                self.cache[k] = None
        # više manjih mesta u jednom upitu: javni Overpass odbija stotine upita zaredom
        batches, weight = [[]], 0
        for g in sorted(groups.items(), key=lambda g: -len(g[1])):
            w = 12 if g[0][0] in BIG else {"city": 4, "town": 2}.get(g[0][1][3], 1)
            if weight + w > 12:
                batches.append([])
                weight = 0
            batches[-1].append(g)
            weight += w
        for batch in filter(None, batches):
            around = [(BIG.get(name, RADIUS[kind]), lat, lon) for (name, (_, lat, lon, kind)), _ in batch]
            q = ('[out:csv("addr:street","addr:housenumber",::lat,::lon;false;"\\t")][timeout:180];('
                 + "".join(f'nwr["addr:housenumber"]["addr:street"](around:{r},{la},{lo});' for r, la, lo in around)
                 + ");out center;")
            print(f"  geocode: {len(batch)} mesta ({batch[0][0][0]}…)", file=sys.stderr, flush=True)
            try:
                rows = [x.split("\t") for x in self.overpass(q).decode("utf-8").splitlines()]
            except RuntimeError as e:
                print(f"  geocode: {', '.join(g[0][0] for g in batch)}: {e}", file=sys.stderr)
                continue
            rows = [(x[0], x[1], float(x[2]), float(x[3])) for x in rows if len(x) == 4 and x[2]]
            for ((_, (_, lat, lon, kind)), todo), (r, _, _) in zip(batch, around):
                town = Town((x for x in rows if dist_m(lat, lon, x[2], x[3]) <= r), (lat, lon), r)
                for k, addr in todo:
                    p = town.find(addr)
                    if not p and kind == "village" and split_address(addr)[1] is None:
                        p = (lat, lon)  # „Mršinci bb“: selo bez kućnog broja, radnja je u centru sela
                    self.cache[k] = [round(p[0], 6), round(p[1], 6)] if p else None
                    if rough and not p:
                        p = town.find(addr, rough=True) or ((lat, lon) if kind in ("village", "hamlet") else None)
                        self.cache["~" + k] = [round(p[0], 6), round(p[1], 6)] if p else None
            self.save()
        self.save()

    def get(self, city: str, address: str) -> tuple[float, float] | None:
        p = self.cache.get(self.key(city, address))
        return tuple(p) if p else None

    def get_rough(self, city: str, address: str) -> tuple[float, float] | None:
        p = self.cache.get("~" + self.key(city, address))
        return tuple(p) if p else None

    def save(self):
        self.path.write_text(json.dumps(dict(sorted(self.cache.items())), ensure_ascii=False, indent=0), "utf-8")
