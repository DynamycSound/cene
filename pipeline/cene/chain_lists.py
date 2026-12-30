"""Spiskovi radnji sa sajtova lanaca. Svaki čitač vraća [{address, city, lat?, lon?, name?, format?, alt?}].

lat/lon su sa sajta i umeju da promaše (Vranje na mapi Planeta Sporta je kod Zlatibora), pa ih stores_official.py proverava.
[alt] je grad u čijoj su okolini sve radnje: po njemu se bira koja je „Kamenica“, i važi kad se „city“ ne nađe.
Lanac čiji sajt nema čitljiv spisak (Mere, PerSu, Trnava, Transkom) ostaje na OSM-u i Overture-u.
"""
from __future__ import annotations

import html
import json
import re
import urllib.parse

from .text import fold, latin

_FIX = {"Ćurpija": "Ćuprija", "Kraguevac": "Kragujevac", "Pokuplje": "Prokuplje",
        "Sr.Mitrovica": "Sremska Mitrovica", "Sr.Mihaljevci": "Sremski Mihaljevci", "D.Tovarnik": "Donji Tovarnik",
        "D. Petrovci": "Donji Petrovci"}
_PHONE = re.compile(r"^\(?0\d{2}\s*[ /-]?\s*\d")


def tidy(s: str) -> str:
    """HTML ili ćirilica -> čist tekst latinicom; „ČAČAK“ -> „Čačak“."""
    s = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", s or ""))).strip(" ,;")
    if s.isupper() and len(s) > 3:
        s = " ".join({"BB": "bb", "I": "i"}.get(w, w if w in ("JNA", "II") else w.capitalize()) for w in s.split())
        s = re.sub(r"(Petra|Aleksandra) i\b", r"\1 I", s)
    return latin(s)


def shop(city: str, address: str, lat=None, lon=None, **more) -> dict:
    city, address = tidy(city), tidy(address)
    city = re.sub(r"\s*-?\s*\d+$", "", city)  # „Čačak 2“ je druga radnja u Čačku
    city = re.sub(r"(?<=[a-zšđčćž])-(?=[A-ZŠĐČĆŽ])", ", ", city)  # „Novi Sad-Futog“
    for a, b in _FIX.items():
        city = city.replace(a, b)
    head, _, rest = address.partition(",")
    if rest and not re.search(r"\d", head) and re.search(r"\d", rest):  # „Kragujevac, Kosovska 8A“
        address = rest.strip()
        if fold(head) not in fold(city):
            city = f"{city}, {head}"
    main = city.split(",")[0]
    if main and fold(address).endswith(", " + fold(main)):  # „Veselina Milikića 7, Čačak“
        address = address[:-len(main)].strip(" ,")
    if main and fold(address).startswith(fold(main) + " ") and len(address) > len(main) + 5:
        address = address[len(main):].strip(" ,")
    address = re.sub(r"(?<=[^\W\d_]{3})(?=\d)", " ", re.sub(r"^[Uu]l(ica)?[. ]\s*", "", address))
    s = {"city": city, "address": address, **{k: v for k, v in more.items() if v}}
    try:
        la, lo = float(lat), float(lon)
        if 41.8 < la < 46.2 and 18.8 < lo < 23.05:
            s |= {"lat": round(la, 6), "lon": round(lo, 6)}
    except (TypeError, ValueError):
        pass
    return s


def tokens(page: str) -> list[str]:
    """Vidljiv tekst stranice, parče po parče."""
    page = re.sub(r"<(script|style|svg)[\s\S]*?</\1>", "", page)
    t = (re.sub(r"\s+", " ", html.unescape(x)).strip() for x in re.split(r"<[^>]+>", page))
    return [x for x in t if x]


def squash(page: str) -> str:
    return re.sub(r"\s+", " ", page)


def json_after(page: str, marker: str):
    """JSON koji počinje odmah posle [marker]-a u stranici."""
    i = page.index(marker) + len(marker)
    return json.JSONDecoder().raw_decode(page, i + len(page[i:]) - len(page[i:].lstrip()))[0]


def addr_city(text: str) -> tuple[str, str]:
    """„Kruševačka 18, Aleksandrovac“ -> (adresa, mesto)."""
    a, _, c = text.rpartition(",")
    return (a, c) if a else (text, "")


def matijevic(p):
    return [shop(m[1], m[2]) for m in re.finditer(r'data-mesto="([^"]+)"[\s\S]*?nsbmc-adresa">([^<]*)<', p)]


def kengur(p):
    return [shop(s["grad"], s["adresa"], s["lat"], s["lng"], place=s["objekat"]) for s in json.loads(p)["prodavnice"]]


def svetofor(p):
    t = tokens(p)
    t = t[t.index("Наши маркети") + 1:]
    t = t[: next(i for i, x in enumerate(t) if x.startswith("Изнајмљивање"))]
    t = [x for x in t if not x.startswith("телефон") and not _PHONE.match(x)]
    return [shop(c, a) for c, a in zip(t[::2], t[1::2])]


def dm(p):
    return [shop(s["address"]["city"], s["address"]["street"], s["location"]["lat"], s["location"]["lon"])
            for s in json.loads(p)["stores"] if s["countryCode"] == "RS"]


def benu(p):
    rx = (r'item__lng">([^<]*)<[\s\S]*?item__lat">([^<]*)<[\s\S]*?item__name">([^<]*)<[\s\S]*?item__html">([\s\S]*?)</pre>')
    out = []
    for m in re.finditer(rx, p):
        a = re.search(r'class="mb-1">\s*(.*?)\s*<br', html.unescape(m[4]), re.S)
        parts = [x.strip() for x in (a[1] if a else "").split(",")]
        if parts and re.fullmatch(r"\d{5}", parts[-1]):
            parts.pop()
        out.append(shop(parts[-1] if len(parts) > 1 else "", ", ".join(parts[:-1]) or parts[0], m[2], m[1]))
    return out


def aroma(p):
    out = []
    for s in json_after(p, '__storedata">'):
        loc = s["location"]
        # adresa je slobodan tekst („Olge Jovanović 2, 11000 Beograd“, nekad i sa ocenom), a mesto daje i njihova mapa
        a = re.split(r",|\b\d{5}\b|\busluž| – ", tidy(s["address"]))[0]
        out.append(shop(loc.get("city") or "", a, loc.get("lat"), loc.get("lng"), name=tidy(s["title"])))
    return out


def idea(p):
    lists = [json.loads(html.unescape(x)) for x in re.findall(r"data-list='(\[\{[\s\S]*?\])'", p)]
    return [shop("", s["address"], s["lat"], s["lng"], format=s["type"], name=s["type"].capitalize()) for s in lists[0]]


def roda(p):
    out = []
    for m in re.finditer(r'\{"item":\{"title"', p):
        s = json.JSONDecoder().raw_decode(p, m.start())[0]
        i = s["item"]
        out.append(shop(i["city"], i["address"], i["latitude"], i["longitude"], format="RODA", name=i["storeType"] or "Roda"))
    return out


def europrom(p):
    t, out = tokens(p), []
    for i, x in enumerate(t):
        if i < 2 or not _PHONE.match(x):
            continue
        title, a = t[i - 2], t[i - 1]
        if not title.isupper():  # sedište i kontakt, ne radnja
            continue
        village = re.match(r"(?:Село )?(.+?) бб$", a)
        if "," in a:
            addr, city = addr_city(a)
            out.append(shop(city, addr, alt="Valjevo"))
        elif village and (a.startswith("Село") or fold(village[1]) == fold(title)):
            out.append(shop(village[1], a, alt="Valjevo"))
        else:
            out.append(shop(title, a, alt="Valjevo"))
    return out


def vero(p):
    rx = r'premium-pin" data-lng="([^"]*)" data-lat="([^"]*)"[\s\S]*?info-title\'>([^<]*)<'
    return [shop(re.sub(r"^.*? - ", "", m[3]), "", m[2], m[1]) for m in re.finditer(rx, p)]


def planeta(p):
    out = []
    for block in re.split(r'class="planeta-city-container"', p)[1:]:
        city = re.search(r'data-city="([^"]*)"', block)[1]
        out += [shop(city, m[3], m[1], m[2]) for m in
                re.finditer(r'store--title" data-lat="([^"]*)" data-lng="([^"]*)"[^>]*>([^<]*)<', block)]
    return out


def eurosam(p):
    return [shop(*reversed(addr_city(tidy(m[1]))), alt="Šabac") for m in
            re.finditer(r'r-br-bedz">\d+</span></td>\s*<td>[\s\S]*?</td>\s*<td>([^<]*)</td>', p)]


def luki(p):
    out = []
    for m in re.finditer(r'class="info-box">\s*<h6>([^<]*)</h6>\s*<span>([^<]*)<', p):
        a = re.match(r"(.*?)\s*/\s*([^\d/][^/]*?)\s*(/|$)", tidy(m[2]))
        if a:
            out.append(shop(a[2], a[1]))
    return out


def okov(p):
    point = {m[3]: (m[1], m[2]) for m in re.finditer(r'maps/embed/v1/place\?[^"]*?q=([\d.]+)%2C([\d.]+)[^"]*" title="([^"]*)"', p)}
    out = []
    for block in p.split('<h1 class="page-title">')[1:]:
        t = tokens(block)
        out.append(shop(t[0].removeprefix("Okov ").replace(" - ", ", "), t[t.index("adresa") + 1], *point.get(t[0], ())))
    return out


def sumadija(p):
    return [shop(s["city"], s["street"], s["lat"], s["lng"]) for s in json.loads(p)]


def medius(p):
    out = []
    for m in re.finditer(r'L\.marker\(\s*\[([\d.]+),([\d.]+)\][\s\S]*?bindPopup\("((?:[^"\\]|\\.)*)"', p):
        rows = re.split(r"<br\s*/?>", json.loads(f'"{m[3]}"'))
        a, c = addr_city(tidy(rows[1]))
        out.append(shop(c, a, m[1], m[2]))
    return out


def senta(p):
    return [shop(*reversed(addr_city(s["address"])), s["lat"], s["lng"], name=s["title"]) for s in json_after(p, "locations = ")]


def vum(p):
    out = []
    for s in json_after(p, '"places":'):
        loc = s["location"]
        out.append(shop(loc.get("city") or "", s["address"].split(",")[0], loc["lat"], loc["lng"]))
    return out


def leon(p):
    rx = r'class="directory-row"[^>]*>\s*<strong>([^<]*)</strong>\s*<span>([^<]*)<'
    return [shop(*reversed(addr_city(html.unescape(m[2])))) for m in re.finditer(rx, p)]


def yuhor(p):
    rx = r'js-map-item" data-id="\d+" data-title="([^"]*)" data-lat="([^"]*)" data-lng="([^"]*)"[\s\S]*?map__item-value">([^<]*)<'
    return [shop(re.split(" [–-] ", html.unescape(m[1]))[0], m[4], m[2], m[3]) for m in re.finditer(rx, p)]


def mikromarket(p):
    out, city = [], ""
    for m in re.finditer(r'<h3[^>]*>\s*([^<]+?)\s*</h3>|ac_title_class">([\s\S]*?)</span>', p):
        if m[1]:
            city = m[1]
        else:
            a = re.sub(r"^\s*ПЈ\s*\d+\s*", "", re.sub(r"<[^>]+>", "", m[2]).strip())
            out.append(shop(city, a))
    return out


def cutura(p):
    t, out = tokens(p), []
    for i, x in enumerate(t):
        if not re.match(r"supermarket\s", x, re.I):
            continue
        body = []
        for y in t[i + 1:i + 6]:
            if re.match(r"supermarket\s", y, re.I) or re.search(r"\d\s*h\b", y):
                break
            if not _PHONE.match(y):
                body.append(y)
        z = next((y for y in body if re.match(r"\d{5}\b", y)), None)
        if z:
            out.append(shop(z[5:].split(",")[0], next((y for y in body if y != z), "bb")))
    return out


def tekijanka(p):
    t = tokens(p)
    out = []
    for i, x in enumerate(t):
        if x.startswith("Prodavnica br") and 0 < i < len(t) - 1:
            a = re.split(r",\s*\d{5}\b", t[i + 1])[0]
            out.append(shop(t[i - 1], a))
    return out


def podunavlje(p):
    return [shop(s["address"], s["description"], s["lat"], s["lng"]) for s in json.loads(p)]


def vp_dima(p):
    out, seen = [], set()
    for u in re.findall(r'href="([^"]*google[^"]*maps[^"]*)"\s+class="map-popup"', p):
        u = html.unescape(u)
        m = re.search(r"[?&]ll=(4\d\.\d+),(2\d\.\d+)", u)
        n = None if m else re.search(r"!2d(2\d\.\d+)!3d(4\d\.\d+)", u)
        pt = (m[1], m[2]) if m else (n[2], n[1]) if n else None
        if pt and pt not in seen:
            seen.add(pt)
            out.append(shop("", "", *pt))
    return out


def maxi(p):
    """Ceo spisak sa maxi.rs. Shop&Go i Profi imaju svoje cenovnike; Mega Maxi na spisku nema (vidi KEEP_FORMAT)."""
    out = []
    for s in json.loads(p)["data"]["storeSearchJSON"]["stores"]:
        name = s.get("localizedName") or ""
        fmt = "Profi" if re.match(r"profi\b", name, re.I) else "Shop and Go" if s["groceryStoreType"] == "SHOPNGO" else "Maxi"
        g = s.get("geoPoint") or {}
        out.append(shop(s["address"]["town"], s["address"]["line1"], g.get("latitude"), g.get("longitude"), format=fmt,
                        name={"Shop and Go": "Shop&Go"}.get(fmt, fmt)))
    return out


def univerexport(p):
    """Podaci su JSON u skripti stranice, pa su navodnici sa kosom crtom."""
    p = p.replace('\\"', '"')
    rx = r'"status":1,"sr_name":[\s\S]*?"address":"([^"]*)","grad":"([^"]*)"[\s\S]*?"lon":"([\d.]*)","lat":"([\d.]*)"'
    return [shop(m[2], m[1], m[4], m[3]) for m in re.finditer(rx, p)]


def gomex(p):
    """data/gomex_radnje.txt: spisak sa gomex.rs/prodavnice od 30.12.2026, prepisan jer ga sajt ne daje bez pregledača."""
    rows = [x.split("|") for x in p.splitlines() if "|" in x]
    return [shop(re.sub(r"^\d+ ", "", c), re.sub(r"\bBR[ .-]+", "", a)) for a, c in rows]


_MAXI = "https://www.maxi.rs/api/v1/?" + urllib.parse.urlencode({
    "operationName": "GetStoreSearch",
    "variables": '{"pageSize":2000,"lang":"sr","query":"","currentPage":0,"options":"STORELOCATOR_MINIFIED"}',
    # „persisted query“ njihovog sajta; kad ga promene, važi poslednji preuzet spisak
    "extensions": '{"persistedQuery":{"version":1,"sha256Hash":"9dc67fed7b358c14d80bbd04c6524ef76f4298a142ed7ab86732442271f4ad46"}}'})
_OKOV = "https://www.okov.rs/sr/prodavnice/"
LISTS: dict[str, tuple[tuple[str, ...], object]] = {
    "maxi": ((_MAXI,), maxi),
    "univerexport": (("https://univerexport.rs/sr/prodavnice",), univerexport),
    "gomex": (("data/gomex_radnje.txt",), gomex),
    "matijevic": (("https://matijevic.rs/prodajna-mesta/",), matijevic),
    "kengur": (("https://statovac.com/prodavnice-api.php?market=rs",), kengur),
    "beltorg": (("https://svetofor.rs/kontakt/",), svetofor),
    "dm": (("https://store-data-service.services.dmtech.com/stores/bbox/46.2%2C18.8%2C42.2%2C23.1",), dm),
    "apotekarska-ustanova-benu": (("https://benu.rs/benu-apoteke-radno-vreme-adrese-i-telefoni",), benu),
    "aroma": (("https://aromamarketi.rs/lokacije/",), aroma),
    "idea": (("https://www.idea.rs/Prodavnice",), idea),
    "idea/roda": (("https://roda.rs/roda-prodavnice--p-1",), roda),
    "europrom": (("https://europrom.rs/prodajni-objekti/",), europrom),
    "veropoulos": (("https://www.supervero.rs/super-vero-prodavnice/",), vero),
    "planeta-sport": (("https://planetasport.rs/lokali",), planeta),
    "euro-sa-m": (("https://eurosam.rs/maloprodajni-objekti/",), eurosam),
    "luki": (("https://www.luki.co.rs/supermarketi",), luki),
    "okov": ((_OKOV + "601", _OKOV + "602", _OKOV + "603"), okov),
    "sumadija": (("https://sumadijamarket.rs/wp-admin/admin-ajax.php?action=asl_load_stores&load_all=1&layout=1",), sumadija),
    "medius-nova-pazova": (("https://medius.rs/prodajna-mreza/",), medius),
    "senta": (("https://spmarketi.com/index.php/maloprodaja",), senta),
    "vum": (("https://vumdoo.com/maloprodajni-objekti/",), vum),
    "leon-conditors": (("https://www.leon.co.rs/prodavnice",), leon),
    "yuhor": (("https://yuhor.rs/yuhor-ducan/",), yuhor),
    "mikromarket": (("https://mikromarket.rs/%D0%BF%D1%80%D0%BE%D0%B4%D0%B0%D0%B2%D0%BD%D0%B8%D1%86%D0%B5/",), mikromarket),
    "cutura": (("https://www.cutura.rs/marketi",), cutura),
    "tekijanka": (("https://www.tekijanka.com/maloprodajni-objekti1/",), tekijanka),
    "podunavlje": (("https://podunavlje.rs/wp-json/wpgmza/v1/markers",), podunavlje),
    "vp-dima": (("https://vpdima.rs/",), vp_dima),
}

# spisak na sajtu nije ceo, pa se radnje iz OSM-a kojih na njemu nema ne brišu
PARTIAL = {"vp-dima"}
# format koga na spisku lanca nema: te radnje ostaju iz OSM-a
KEEP_FORMAT = {"maxi": "Mega Maxi"}

# tržni centri objavljuju zakupce, pa se tu vide i radnje lanaca bez svog spiska (Maxi, Lilly, Laguna)
MALLS_URL = "https://www.bigcenters.rs/"


def mall_links(page: str) -> list[str]:
    skip = r"en|blog|o-nama|wp-content|wp-json|podgorica"
    return sorted(set(re.findall(rf'href="(https://www\.bigcenters\.rs/(?!(?:{skip})/)[a-z-]+/)"', page)))


def mall_address(page: str) -> tuple[str, str, str] | None:
    """Kontakt strana centra: „BIG Čačak – Nikole Tesle 11, 32000 Čačak bigcacak@…“ -> (centar, adresa, mesto)."""
    text = " ".join(tokens(page))
    m = re.search(r"(BIG (?!CEE)[^–@:]{3,30}?) – ([^@+]{5,70}?)(?=\s\+?\d{3,}\s|\s\+|\s\S+@|\sBIG CEE)", text)
    if not m:
        return None
    parts = [re.sub(r"\b\d{5}\b", "", x).strip() for x in m[2].split(",")]
    parts = [x for x in parts if x and x != "Srbija"]
    city = " ".join(parts[1:2]) or re.sub(r"^BIG( FASHION)?( OUTLET)? ", "", m[1])
    return m[1].strip(), parts[0], tidy(city)


def mall_tenants(items: list[dict]) -> list[str]:
    return [html.unescape(x["title"]["rendered"]).strip() for x in items]


def tenant_chain(title: str, town: str, names: list[tuple[str, str]]) -> str | None:
    """„Lilly Drogerie Čačak“ -> lilly; „Metro obuća Novi Sad“ nije Metro. [names] = (ime lanca iz fold, slug)."""
    extra = set(re.findall(r"[a-z]+", fold(town))) | {"drogerie", "apoteka", "centar", "beograd", "supermarket", "market"}
    t = fold(title)
    for n, slug in names:
        if t == n or t.startswith(n + " ") and set(re.findall(r"[a-z0-9&]+", t[len(n):])) <= extra:
            return slug
    return None
