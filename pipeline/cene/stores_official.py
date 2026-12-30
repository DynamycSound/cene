"""Radnje sa zvaničnih spiskova -> dopunjuju data/stores.json i data/stores_other.json.

OSM ume da kasni ili da radnju vodi pod drugim imenom (Proleter u Čačku je u OSM-u „LM“):
- za lance koji na svom sajtu objavljuju spisak radnji važi njihov spisak (chain_lists.py), i kad sajt sutra ne radi
  (data/stores_official.json);
- radnje lanaca u tržnim centrima BIG su na sajtovima tih centara;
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
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from . import chain_lists, pharmacies
from .chain_lists import KEEP_FORMAT, LISTS, MALLS_URL, PARTIAL, squash
from .geocode import Geocoder, split_address, street_score
from .http import BROWSER_UA, HttpError, get_bytes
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
    if slug not in ALIASES:
        return others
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


def same_street(a: dict, b: dict) -> bool:
    (sa, na, _), (sb, nb, _) = split_address(a["address"]), split_address(b["address"])
    return bool(na and na == nb and street_score(sa, sb) >= .75)


def prepare(official: list[dict], geo: Geocoder) -> list[tuple]:
    """Izbaci pogrešne tačke sa sajta i nepoznata mesta; vrati šta treba potražiti po adresi."""
    for s in official:
        around = geo.center(s["alt"]) if s.get("alt") else None
        c = geo.center(s["city"], around) if s["city"] else None
        far = c and "lat" in s and not geo.center(s["city"], (s["lat"], s["lon"]))
        if far and geo.place(s["city"], "")[1][3] in ("city", "town"):  # tačka na sajtu je u drugom gradu
            del s["lat"], s["lon"]
        if not c and s.get("alt"):
            s["city"] = s["alt"]
        s["hint"] = (s["lat"], s["lon"]) if "lat" in s else around
    return [(s["city"], s["address"], s["hint"]) for s in official if s["city"]]


def locate(official: list[dict], known: list[dict], geo: Geocoder, full: bool = True) -> tuple[list[dict], dict]:
    """Zvanični spisak + radnje istog lanca koje mapa već zna -> radnje sa tačnim mestom.

    Mesto po redu poverenja: tačka sa mape (OSM) kad je to ista radnja, kućni broj iz adrese, pa mapa sa sajta lanca.
    Adrese moraju biti već potražene: geo.resolve(prepare(...), rough=True).
    [full] = spisak je potpun: radnja koje na njemu nema je zatvorena, pa ne ide na mapu.
    """
    rough = set()  # mesto samo sa sajta: može da promaši i kilometar
    for i, s in enumerate(official):
        p = geo.get(s["city"], s["address"])
        if p and ("lat" not in s or dist_m(*p, s["lat"], s["lon"]) < 8000):
            s["lat"], s["lon"] = p
        else:
            rough.add(i)
            p = geo.get_rough(s["city"], s["address"])
            if p and "lat" not in s:
                s["lat"], s["lon"] = p
    pairs = []
    for i, s in enumerate(official):
        for j, k in enumerate(known):
            d = dist_m(s["lat"], s["lon"], k["lat"], k["lon"]) if "lat" in s else None
            if d is None:
                c = geo.center(s["city"], s.get("hint"))
                if c and dist_m(*c, k["lat"], k["lon"]) < 15_000 and same_street(s, k):
                    pairs.append((0, i, j))
            elif d < (1200 if i in rough else 400) or d < 3000 and same_street(s, k):
                pairs.append((d, i, j))
    used_i, used_j = set(), set()
    for _, i, j in sorted(pairs):
        if i in used_i or j in used_j:
            continue
        used_i.add(i)
        used_j.add(j)
        s, k = official[i], known[j]
        s |= {"lat": k["lat"], "lon": k["lon"], "osm_id": k.get("osm_id"), "format": s.get("format") or k["format"],
              "address": s["address"] or k["address"], "city": s["city"] or k["city"]}
    lost = [s for s in official if "lat" not in s]
    centers = [c for s in lost if (c := geo.center(s["city"], s.get("hint")))]
    # radnja sa spiska bez nađene adrese može biti baš ova sa mape, zato ona ostaje
    rest = [k for j, k in enumerate(known) if j not in used_j
            and (not full or any(dist_m(*c, k["lat"], k["lon"]) < 8000 for c in centers))]
    stats = {"list": len(official), "osm": len(used_i), "lost": lost, "kept": len(rest),
             "closed": [k for j, k in enumerate(known) if j not in used_j and k not in rest]}
    out: list[dict] = []
    for s in [s for s in official if "lat" in s] + rest:  # ista radnja dva puta na spisku ili na mapi
        if not any(dist_m(s["lat"], s["lon"], o["lat"], o["lon"]) < 30 and
                   (not s["address"] or not o["address"] or fold(s["address"]) == fold(o["address"]) or same_street(s, o)) for o in out):
            out.append(s)
    return out, stats


def as_store(s: dict, slug: str, name: str) -> dict:
    addr = f"{s['address']} ({s['place']})" if s.get("place") else s["address"]
    return {"chain": slug, "format": s.get("format"), "name": s.get("name") or name, "address": addr, "city": s["city"],
            "lat": s["lat"], "lon": s["lon"], "osm_id": s.get("osm_id")}


def read_list(url: str) -> str:
    if url.startswith("data/"):
        return Path(url).read_text("utf-8")
    h = {"User-Agent": BROWSER_UA, "content-type": "application/json", "x-apollo-operation-name": "GetStoreSearch"} if "maxi.rs/api" in url else None
    return squash(get_bytes(url, h, timeout=60).decode("utf-8"))


def fetch_lists(failed: list[str]) -> dict[str, list[dict]]:
    """Svi spiskovi iz chain_lists.py. Prazan ili prepolovljen spisak je greška, ne vest da su radnje zatvorene."""
    def one(item):
        key, (urls, parse) = item
        try:
            got = parse("\n".join(read_list(u) for u in urls))
            return key, got, None if got else "nijedna radnja, stranica se verovatno promenila"
        except (HttpError, ValueError, KeyError, IndexError, TypeError, AttributeError, StopIteration) as e:
            return key, [], f"{type(e).__name__}: {e}"
    out = {}
    with ThreadPoolExecutor(8) as ex:
        for key, got, err in ex.map(one, LISTS.items()):
            if err:
                print(f"  {key}: {LISTS[key][0][0]}: {err}", file=sys.stderr)
                failed.append(key)
            else:
                out[key] = got
    return out


def fetch_malls() -> list[dict]:
    """Zakupci tržnih centara BIG: [{mall, address, city, tenants}]."""
    text = lambda u: get_bytes(u, timeout=60).decode("utf-8")
    out = []
    for link in chain_lists.mall_links(text(MALLS_URL)):
        where = chain_lists.mall_address(text(link + "kontakt/"))
        if not where:
            print(f"  BIG: nema adrese na {link}kontakt/", file=sys.stderr)
            continue
        names, page = [], 1
        while True:
            got = json.loads(text(f"{link}wp-json/wp/v2/prodavnice?per_page=100&page={page}&_fields=title"))
            names += chain_lists.mall_tenants(got)
            page += 1
            if len(got) < 100:
                break
        out.append({"mall": where[0], "address": where[1], "city": where[2], "tenants": names})
    return out


def add_malls(malls: list[dict], stores: list[dict], geo: Geocoder, chains) -> int:
    """Radnja lanca u tržnom centru koje na mapi nema u krugu od 500 m."""
    names = sorted(((fold(n), c.slug) for c in chains for n in {c.name, *c.osm}), key=lambda x: -len(x[0]))
    title = {c.slug: c.name for c in chains}
    near, n = Near(stores), 0
    for m in malls:
        # lanac sa svojim spiskom već zna gde je centar; tek onda adresa
        own = [s for s in stores if m["mall"].lower() in s["address"].lower()]
        pt = (own[0]["lat"], own[0]["lon"]) if own else geo.get(m["city"], m["address"]) or geo.get_rough(m["city"], m["address"])
        if not pt:
            print(f"  {m['mall']}: adresa nije nađena: {m['address']}, {m['city']}", file=sys.stderr)
            continue
        for slug in {chain_lists.tenant_chain(t, f"{m['city']} {m['mall']}", names) for t in m["tenants"]} - {None}:
            if any(s["chain"] == slug for s in near.within(*pt, 500)):
                continue
            s = {"chain": slug, "format": "IDEA" if slug == "idea" else "Maxi" if slug == "maxi" else None, "name": title[slug],
                 "address": f"{m['address']} ({m['mall']})", "city": m["city"], "lat": pt[0], "lon": pt[1], "osm_id": None}
            stores.append(s)
            near.add(s)
            n += 1
    return n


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
    ap.add_argument("--official", default="data/stores_official.json", help="poslednji spiskovi sa sajtova lanaca, za kad sajt ne radi")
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

    chains = known_chains(Path(a.chains), Path(a.sources))
    lists = read(a.official) or {}
    lists |= fetch_lists(failed)
    try:
        lists["malls"] = fetch_malls()
    except (HttpError, ValueError, KeyError) as e:
        print(f"  BIG: {e}", file=sys.stderr)
        failed.append("BIG")
    raw = json.dumps(lists, ensure_ascii=False, indent=0)
    malls, _ = lists.pop("malls", []), lists.pop("complete", None)
    by_slug: dict[str, list] = {}
    for key, items in lists.items():
        by_slug.setdefault(key.split("/")[0], []).extend(items)
    title = {c.slug: c.name for c in chains}
    complete = ["proleter"]
    try:  # sve odjednom, da se adrese svakog grada skinu samo jednom
        geo.resolve([x for items in by_slug.values() for x in prepare(items, geo)]
                    + [(m["city"], m["address"], None) for m in malls], rough=True)
    except RuntimeError as e:
        print(f"  adrese nisu proverene: {e}", file=sys.stderr)
        failed.append("adrese")
    for slug, items in by_slug.items():
        known = [s for s in stores if s["chain"] == slug]
        keep = [s for s in known if s["format"] and s["format"] == KEEP_FORMAT.get(slug)]
        known = [s for s in known if s not in keep]
        full = slug not in PARTIAL and len(items) >= .8 * len(known)
        if full:
            complete.append(slug)
        try:
            placed, st = locate(items, known, geo, full)
        except RuntimeError as e:
            print(f"  {slug}: ostaje OSM: {e}", file=sys.stderr)
            failed.append(slug)
            continue
        stores = merge(stores, slug, [s if "chain" in s else as_store(s, slug, title.get(slug, slug)) for s in placed] + keep)
        print(f"  {slug}: na spisku {st['list']}, na mapi već {st['osm']}, bilo {len(known)} -> {len(placed)}"
              f" (zatvoreno {len(st['closed'])}, bez nađene adrese {len(st['lost'])})", file=sys.stderr)
        for s in st["lost"]:
            print(f"      nije nađeno: {s['address']}, {s['city']}", file=sys.stderr)
    try:
        print(f"  tržni centri BIG: dodato {add_malls(malls, stores, geo, chains)}", file=sys.stderr)
    except RuntimeError as e:
        print(f"  tržni centri BIG: {e}", file=sys.stderr)
        failed.append("BIG")

    # Overture ne dodaje radnje lancima čiji je spisak potpun
    Path(a.official).write_text(json.dumps(json.loads(raw) | {"complete": complete}, ensure_ascii=False, indent=0), "utf-8")

    matcher = _matcher(chains)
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
