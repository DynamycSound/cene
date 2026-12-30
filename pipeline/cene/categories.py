"""Nazivi kategorija iz Pravilnika: lanci ih pišu velikim slovima, bez kvačica ili skraćeno."""
from __future__ import annotations

from .text import fold

OFFICIAL = [
    "Mleko, mlečni i mešoviti proizvodi, jaja", "Bezalkoholna pića, kafa, čaj", "Sveže voće i povrće",
    "Prerada voća i povrća i biljni namazi", "Hleb i peciva", "Mahunarke", "Smrznuti proizvodi",
    "Sveže i prerađeno meso", "Sveža i prerađena riba", "Slani konditori", "Slatki konditori i cerealije",
    "Šećer i med", "Brašno, dodaci za pečenje i kolače i praškasti deserti", "Testenine i kore", "Ulja i masti",
    "Sirće", "Pirinač i druge žitarice", "Supe, so, začini i prilozi jelima", "Kućna hemija",
    "Papirna i kuhinjska galanterija", "Lična higijena i kozmetika", "Hrana za bebe", "Pelene", "Alkoholna pića",
    "Hrana za kućne ljubimce",
]
_BY_FOLD = {fold(c)[:18]: c for c in OFFICIAL}


def category_name(raw: str) -> str:
    f = " ".join(fold(raw).split())
    if not f:
        return ""
    hit = _BY_FOLD.get(f[:18])
    return hit or raw.strip()[:1].upper() + raw.strip()[1:].lower()
