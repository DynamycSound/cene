"""Sve privatne apoteke sa adresama: zvanični spisak RFZO-a (apoteke sa ugovorom i njihovi ogranci)."""
from __future__ import annotations

import html
import io
import re
import zipfile
from urllib.parse import urljoin

from .http import get_bytes
from .text import fold

PAGE = "https://www.rfzo.rs/davaoci-zdravstvenih-usluga/ugovaranje-apoteke/priv-apo"


def read_xlsx(data: bytes) -> list[dict[str, str]]:
    """Prvi list xlsx-a kao redovi {kolona: tekst}; dovoljno za prostu tabelu, bez dodatnih biblioteka."""
    z = zipfile.ZipFile(io.BytesIO(data))
    text = lambda s: html.unescape("".join(re.findall(r"<t[^>]*>([^<]*)</t>", s)))
    shared = [text(s) for s in re.findall(r"<si>(.*?)</si>", z.read("xl/sharedStrings.xml").decode("utf-8"), re.S)]
    rows = []
    for row in re.findall(r"<row.*?</row>", z.read("xl/worksheets/sheet1.xml").decode("utf-8"), re.S):
        d = {}
        for attrs, body in re.findall(r"<c ([^>]*?)(?:/>|>(.*?)</c>)", row, re.S):
            col, v = re.search(r'r="([A-Z]+)', attrs)[1], re.search(r"<v>(.*?)</v>", body or "")
            if v:
                d[col] = shared[int(v[1])] if 't="s"' in attrs else html.unescape(v[1])
            elif 't="inlineStr"' in attrs:
                d[col] = text(body)
        rows.append(d)
    return rows


_QUOTED = re.compile(r"[\"“”„'’,]{1,2}([^\"“”„]{2,}?)[\"“”’']{1,2}")
_PREFIX = re.compile(r"^\s*(apotekarska ustanova|apoteka privatna praksa|privatna apoteka|zu apoteka|apoteka)\s*", re.I)


def shop_name(owner: str, branch: str) -> str:
    owner, branch = (re.sub(r"\s+", " ", x or "").strip() for x in (owner, branch))
    own = _PREFIX.sub("", owner).strip(" \"“”„'’,")
    if "APTK" in own:
        own = "Maelia"  # firma se zove APTK.RS, a na radnji piše Maelia
    elif "#" in branch:  # „Maelia #41“, firma se zove APTK.RS
        own = branch.split("#")[0].strip()
    elif (q := _QUOTED.search(branch)) and not set(fold(own).split()) & set(fold(q[1]).split()):
        own = q[1].strip()  # ogranak pod svojim imenom: „Ogranak Apoteka "Vidaković"“
    own = re.sub(r"[\"“”„]", "", own)
    return f"Apoteka {own}" if own and "apotek" not in fold(own) else own or "Apoteka"


def parse(rows: list[dict[str, str]]) -> list[dict]:
    """Kolone se traže po naslovu, da nova kolona u spisku ne pomeri adrese."""
    head = next((i for i, r in enumerate(rows) if any("naziv" == fold(v).strip() for v in r.values())), None)
    if head is None:
        raise ValueError("RFZO spisak apoteka nema očekivano zaglavlje")
    col = {}
    for c, v in rows[head].items():
        v = fold(v).strip()
        for key, rx in (("city", r"^mesto"), ("owner", r"^naziv$"), ("branch", r"^ogranak"),
                        ("addr2", r"^adresa ogranka"), ("addr", r"^adresa$")):
            if re.search(rx, v):
                col.setdefault(key, c)
                break
    if len(col) < 5:
        raise ValueError(f"RFZO spisak apoteka: nađene samo kolone {sorted(col)}")
    out = []
    for r in rows[head + 1:]:
        g = lambda k: re.sub(r"\s+", " ", r.get(col[k], "")).strip()
        addr = g("addr2") or g("addr")
        if not g("owner") or not addr:
            continue
        out.append({"name": shop_name(g("owner"), g("branch")), "owner": g("owner"),
                    "address": re.sub(r"\s*\b(broj|br\.?)\s*(?=\d)", " ", addr).strip(" ,"), "city": g("city")})
    return out


def fetch() -> list[dict]:
    page = get_bytes(PAGE).decode("utf-8")
    m = re.search(r'href="([^"]+\.xlsx)"[^>]*>(?:\s|<[^>]+>)*Списак приватних апотека', page)
    if not m:
        raise ValueError(f"nema linka na spisak apoteka: {PAGE}")
    return parse(read_xlsx(get_bytes(urljoin(PAGE, m[1]))))
