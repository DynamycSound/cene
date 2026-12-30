"""Osnovne namirnice koje svako kupuje, a svaki lanac ih vodi pod drugim barkodom.

Običan beli hleb od 500 g (tip 500, „sava“) ima cenu ograničenu uredbom i svaka pekara svoj barkod, a jaja se biraju
po veličini, ne po farmi. Bez ovoga bi izgledalo da ih skoro nigde nema. Dodaju se kao zajednički proizvodi, a
pojedinačni ostaju u bazi.
"""
from __future__ import annotations

import re
from collections import defaultdict
from dataclasses import replace
from statistics import median

from .text import fold

# oznaka: (naziv, ispod naziva, dodatne reči za pretragu)
BASICS = {
    "hleb-beli": ("Hleb beli 500 g", "Razne pekare", "obican sava t-500 500g vekna uredba"),
    "jaja-m-10": ("Jaja M 10 kom", "Razne farme", "jaje kokosija sveza konzumna 10/1"),
    "jaja-l-10": ("Jaja L 10 kom", "Razne farme", "jaje kokosija sveza konzumna 10/1"),
    "jaja-m-30": ("Jaja M 30 kom", "Razne farme", "jaje kokosija sveza konzumna 30/1 karton"),
    "jaja-l-30": ("Jaja L 30 kom", "Razne farme", "jaje kokosija sveza konzumna 30/1 karton"),
}

_WHITE = re.compile(r"\b(t ?-? ?500|tip 500|sava|uredb\w*|urd)\b")
_NOT_WHITE = re.compile(r"rez|secen|integral|crn|polubel|poli?bel|tost|toast|mini|raz[ae]n|kukuruz|semen|zrn|mesan|graham|glut"
                        r"|krompir|tamn|spelt|ovs|heljd|lepinj|kifl|zemi|bageti?|suv|dvopek")
_GRAMS = re.compile(r"(?<![\d.,-])(\d+(?:[.,]\d+)?) ?(kg|gr|g)\b")
_CAP = 66.0  # uredba: beli hleb T-500 od 500 g najviše 65 din

_NOT_EGGS = re.compile(r"prepel|organ|omega|selen|vitamin|slobod|sl\.? ?uz|cok|kinder|farba|boj[ae]|testen|kalup|\bnp|promise|x ?\d|\d ?x")
_PACK = re.compile(r"(?<!\d)(10|30) ?/ ?1(?!\d)")
_CLASS = re.compile(r"(?<![a-z])(xl|[sml])(?=[^a-z]|grup|klas|$)")
_EGGS = {"10": (110, 330), "30": (300, 750)}


def basic_slug(name: str, category: str, price: float) -> str | None:
    n, cat = fold(name), fold(category)
    if "hleb" in n and cat.startswith("hleb"):
        grams = {round(float(q.replace(",", ".")) * (1000 if u == "kg" else 1)) for q, u in _GRAMS.findall(n)}
        plain = _WHITE.search(n) or ("bel" in n and grams == {500})
        return "hleb-beli" if plain and not _NOT_WHITE.search(n) and grams <= {500} and 40 <= price <= _CAP else None
    if "jaja" in n and cat.startswith("mleko") and not _NOT_EGGS.search(n):
        pack, size = {*_PACK.findall(n)}, {*_CLASS.findall(n)}
        if len(pack) == 1 and size in ({"m"}, {"l"}):
            p, (lo, hi) = pack.pop(), _EGGS[next(iter(_PACK.findall(n)))]
            return f"jaja-{size.pop()}-{p}" if lo <= price <= hi else None
    return None


def add_basics(rows: dict) -> dict:
    groups: dict[tuple, list] = defaultdict(list)
    for r in rows.values():
        if slug := basic_slug(r.name, r.category, r.price):
            groups[r.chain, r.format, slug].append(r)
    out = dict(rows)
    for (chain, fmt, slug), rs in groups.items():
        eff = lambda r: r.sale_price or r.price
        # u cenovnicima ostaju i stavke koje se više ne prodaju („hleb 42,78“ pored deset po 65): odskaču naniže
        floor = 0.8 * median(r.price for r in rs)
        best = min((r for r in rs if r.price >= floor), key=eff)
        out[chain, fmt, f"v:{slug}"] = replace(best, key=f"v:{slug}", ean=f"v:{slug}", produce=slug)
    return out
