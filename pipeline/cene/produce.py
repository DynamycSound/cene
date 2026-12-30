"""Sveže voće i povrće: isti proizvod u svim lancima iako nema zajednički barkod.

Rinfuz roba u svakom lancu ima svoju internu šifru („BANANA“ 2831033462057, „Banane, rinfuz 1kg“ bez
barkoda…), pa se bez ovoga cena krompira ili limuna uopšte ne može porediti. Spaja se samo ono što je
sigurno isto: prodaje se na kilogram, a od naziva posle izbacivanja praznih reči ostaje tačno jedna od
poznatih kombinacija. Druga klasa, organsko, mrežice, male gramaže i nepoznate sorte ostaju zasebni.
"""
from __future__ import annotations

import re

from .text import fold

# reči koje ne menjaju proizvod
_NOISE = {"voce", "povrce", "sveze", "svezi", "svez", "sveza", "rf", "rinfuz", "rinf", "kg", "1kg", "1", "domaca",
          "domaci", "domace", "srbija", "svp", "i", "kl", "klasa", "prva", "qvattro"}
# naziv sa bilo čim od ovoga je drugi proizvod i kad ostatak liči
_REJECT = re.compile(r"\b(ii|iii|2 ?kl\w*|bio|organ\w*|mini|baby|kutij\w*|mrez\w*|korpa|pakovan\w*|sus\w*|gajb\w*)\b")

# oznaka: (prikazni naziv, skupovi reči koji znače baš taj proizvod)
_PRODUCE: dict[str, tuple[str, list[str]]] = {
    "banana": ("Banana", ["banana", "banane"]),
    "limun": ("Limun", ["limun", "limun zuti"]),
    "pomorandza": ("Pomorandža", ["pomorandza", "pomorandze", "pomorandja", "narandza", "narandze"]),
    "mandarina": ("Mandarina", ["mandarina", "mandarine"]),
    "klementina": ("Klementina", ["klementina", "klementine", "mandarina klementina", "mandarine klementine"]),
    "grejpfrut-crveni": ("Grejpfrut crveni", ["grejpfrut crveni", "grejp crveni", "crveni grejpfrut"]),
    "grejpfrut": ("Grejpfrut", ["grejpfrut", "grejp", "grejpfrut zuti"]),
    "kivi": ("Kivi", ["kivi"]),
    "nar": ("Nar", ["nar"]),
    "dunja": ("Dunja", ["dunja", "dunje"]),
    "kruska": ("Kruška", ["kruska", "kruske"]),
    "jabuka-ajdared": ("Jabuka ajdared", ["jabuka ajdared", "jabuka ajdar", "jabuka ajdara", "jabuke ajdared"]),
    "jabuka-zlatni-delises": ("Jabuka zlatni delišes", ["jabuka zlatni delises", "jabuka z delises", "jabuke zlatni delises"]),
    "jabuka-crveni-delises": ("Jabuka crveni delišes", ["jabuka crveni delises", "jabuka c delises", "jabuke crveni delises"]),
    "jabuka-gala": ("Jabuka gala", ["jabuka gala", "jabuka crvena gala"]),
    "jabuka-greni-smit": ("Jabuka greni smit", ["jabuka greni smit", "jabuka granny smith", "jabuka greni"]),
    "grozdje-belo": ("Grožđe belo", ["grozdje belo", "belo grozdje"]),
    "grozdje-crno": ("Grožđe crno", ["grozdje crno", "crno grozdje"]),
    "jagoda": ("Jagoda", ["jagoda", "jagode"]),
    "sljiva": ("Šljiva", ["sljiva", "sljive"]),
    "breskva": ("Breskva", ["breskva", "breskve"]),
    "nektarina": ("Nektarina", ["nektarina", "nektarine"]),
    "kajsija": ("Kajsija", ["kajsija", "kajsije"]),
    "lubenica": ("Lubenica", ["lubenica", "lubenice"]),
    "dinja": ("Dinja", ["dinja", "dinje"]),
    "krompir-beli": ("Krompir beli", ["krompir beli", "beli krompir"]),
    "krompir-crveni": ("Krompir crveni", ["krompir crveni", "crveni krompir"]),
    "krompir-mladi": ("Krompir mladi", ["krompir mladi", "mladi krompir"]),
    "batat": ("Batat (slatki krompir)", ["batat", "krompir slatki", "slatki krompir", "krompir slatki batat",
                                         "batat slatki krompir", "krompir batat"]),
    "crni-luk": ("Crni luk", ["luk crni", "crni luk"]),
    "crveni-luk": ("Crveni luk", ["luk crveni", "crveni luk", "luk ljubicasti", "ljubicasti luk"]),
    "beli-luk": ("Beli luk", ["luk beli", "beli luk"]),
    "praziluk": ("Praziluk", ["praziluk", "prazi luk", "luk praziluk"]),
    "sargarepa": ("Šargarepa", ["sargarepa", "mrkva"]),
    "kupus": ("Kupus", ["kupus", "kupus beli"]),
    "kupus-mladi": ("Kupus mladi", ["kupus mladi", "mladi kupus"]),
    "kupus-crveni": ("Kupus crveni", ["kupus crveni", "crveni kupus"]),
    "kiseli-kupus": ("Kiseli kupus", ["kiseli kupus", "kupus kiseli"]),
    "krastavac": ("Krastavac", ["krastavac", "krastavci"]),
    "paradajz": ("Paradajz", ["paradajz", "paradajz crveni"]),
    "paradajz-pink": ("Paradajz pink", ["paradajz pink", "paradajz roze", "paradajz rozi", "paradajz roza"]),
    "paradajz-ceri": ("Paradajz čeri", ["paradajz cherry", "paradajz ceri", "cherry paradajz"]),
    "paprika-babura": ("Paprika babura", ["paprika babura", "babura"]),
    "paprika-silja": ("Paprika šilja", ["paprika silja", "paprika silja crvena", "paprika crvena silja"]),
    "paprika-crvena": ("Paprika crvena", ["paprika crvena", "crvena paprika"]),
    "tikvice": ("Tikvice", ["tikvice", "tikvica"]),
    "patlidzan": ("Plavi patlidžan", ["plavi patlidzan", "patlidzan", "patlidzan plavi"]),
    "karfiol": ("Karfiol", ["karfiol"]),
    "brokoli": ("Brokoli", ["brokoli", "brokula"]),
    "celer-koren": ("Celer koren", ["celer koren", "celer"]),
    "cvekla": ("Cvekla", ["cvekla"]),
    "pastrnjak": ("Paštrnak", ["pastrnjak", "pastrnak", "paskanat"]),
    "persun-koren": ("Peršun koren", ["persun koren"]),
    "bundeva": ("Bundeva", ["bundeva", "bundeva tamburica"]),
    "djumbir": ("Đumbir", ["djumbir", "djumbir koren"]),
    "spanac": ("Spanać", ["spanac"]),
    "sampinjoni": ("Šampinjoni", ["sampinjoni", "sampinjon", "sampinjoni beli"]),
}
# van sezone u cenovnicima ostaju prošle letnje cene robe koje nema na policama („lubenica 19,99“ u decembru)
_SEASON = {"jagoda": (4, 7), "kajsija": (5, 8), "breskva": (5, 9), "nektarina": (5, 9), "sljiva": (7, 10),
           "lubenica": (6, 9), "dinja": (6, 9), "dunja": (9, 12), "krompir-mladi": (3, 7), "kupus-mladi": (3, 7),
           "grozdje-belo": (7, 1), "grozdje-crno": (7, 1)}
_BY_WORDS = {frozenset(a.split()): slug for slug, (_, alts) in _PRODUCE.items() for a in alts}
# „šampinjoni 250g“ i slično se ne prodaju na kilogram; ostalo mora
_SIZE = re.compile(r"(?<![\d.,])(\d+(?:[.,]\d+)?)\s?(kg|gr|g|kom)\b")


def in_season(slug: str, month: int) -> bool:
    if slug not in _SEASON:
        return True
    a, b = _SEASON[slug]
    return a <= month <= b if a <= b else month >= a or month <= b


def produce_slug(name: str, category: str, unit: str, price: float, unit_price: float | None) -> str | None:
    """Oznaka voća/povrća na kilogram, ili None kad nije sigurno šta je."""
    if not fold(category).startswith("sveze voce"):
        return None
    n = fold(name)
    if _REJECT.search(n):
        return None
    for num, u in _SIZE.findall(n):
        if (float(num.replace(",", ".")), u) not in ((1.0, "kg"), (1000.0, "g"), (1000.0, "gr")):
            return None
    # cena mora biti za kilogram: jedinica mere kg (ili „1kg“ u nazivu), a cena po jedinici ista kao cena
    if not (fold(unit).strip(" .").startswith("kg") or re.search(r"\b1 ?kg\b", n)):
        return None
    if unit_price is not None and abs(unit_price - price) > 0.02 * price:
        return None
    words = {w for w in re.findall(r"[a-z]+|\d+kg|\d+", n)} - _NOISE
    return _BY_WORDS.get(frozenset(words))


def produce_name(slug: str) -> str:
    return f"{_PRODUCE[slug][0]} 1 kg"


def search_words(slug: str) -> str:
    """Svi oblici naziva, da pretraga nađe i „banane“ i „banana“."""
    return " ".join(dict.fromkeys(" ".join(_PRODUCE[slug][1]).split()))
