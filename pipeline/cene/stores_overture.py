"""Dopuna radnji iz Overture Maps (otvoreni podaci, izvori Meta/Foursquare/AllThePlaces) za ono čega u OSM-u nema.

Dodaje se samo sigurno: radnja lanca koje u OSM-u nema u krugu od 400 m, i samostalne radnje (apoteke, marketi,
diskonti…) sa visokom pouzdanošću kojih u OSM-u nema. Traži `pip install pyarrow`; bez njega ostaju radnje iz OSM-a.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

from .ingest_gov import known_chains
from .stores_osm import _matcher, match_chain, match_format
from .stores_other import Near, dist_m, kind_of, same_shop, sort
from .text import fold

BUCKET = "overturemaps-us-west-2"
SRB = (18.8, 41.8, 23.05, 46.2)

# Overture vrsta -> (vrsta u aplikaciji, najmanja pouzdanost, šta ime mora da sadrži).
# Vrsta u Overture-u ume da promaši (kladionica ili auto-servis kao „prodavnica hrane“), pa bez jasnog imena ne ide na mapu.
TYPES = {
    **dict.fromkeys(("pharmacy", "drugstore"), ("apoteka", .75, r"apotek|pharm|farm|\blek\b")),
    **dict.fromkeys(("liquor_store", "beer_wine_spirits_store"),
                    ("pice", .75, r"diskont|\bpica\b|vino|wine|piv[ao]|beer|rakij|drink|liquor|whisk|viski|enotek")),
    **dict.fromkeys(("grocery_store", "convenience_store", "superstore"),
                    ("market", .8, r"market|prodavnic|trgovin|diskont|\bstr\b|\bsztr\b|\bsur\b|piljar")),
    "bakery": ("pekara", .85, r"pekar|hleb|kifl|burek|bakery|poslasti|peciv|krofn|djevrek|pogac"),
    "butcher_shop": ("mesara", .8, r"mesar|\bmes[ao]\b|mesn|butcher"),
    **dict.fromkeys(("fast_food_restaurant", "burger_restaurant", "barbecue_restaurant", "pizza_restaurant", "sandwich_shop",
                     "doner_kebab_restaurant", "chicken_restaurant", "food_truck_stand", "pizza_delivery_service"), ("brza_hrana", .7, "")),
    "produce_store": ("voce", .8, r"\bvoc[ea]\b|piljar|povrc"),
}
# vrste u kojima se prepoznaju samo radnje lanaca iz naše liste
CHAIN_TYPES = set(TYPES) | {"warehouse_club_store", "food_and_beverage_store", "beauty_supply_store", "electronics_store",
                            "hardware_store", "home_improvement_store", "department_store", "shopping", "discount_store",
                            "cosmetics_and_fragrance_store", "sporting_goods_store", "bookstore"}
# ime samo kaže šta je („Mesara Šiljo“ zavedena kao veletrgovac mesom), pa je dovoljna manja pouzdanost
NAMED_TYPES = CHAIN_TYPES | {None, "market", "farmers_market", "food_and_drink", "meat_wholesaler", "shopping_mall", "health_care",
                             "pharmaceutical_company", "specialty_foods_store", "restaurant"}
NAMED_CONF = .6
_NOT_SHOP = re.compile(r"magacin|centrala|uprava|distribut|veleprod|optic|optik|veterin|poljopriv|\bpet\b|addiction|bolnic|ordinac|"
                       r"parket|auto|servis|oprema|vinarij|destiler|winery|hotel|restoran|stop ?(&|and|i) ?shop")


def fetch() -> list[dict]:
    import pyarrow.compute as pc
    import pyarrow.dataset as ds
    import pyarrow.fs as fs
    s3 = fs.S3FileSystem(anonymous=True, region="us-west-2", proxy_options=os.environ.get("HTTPS_PROXY"))
    releases = sorted(f.path for f in s3.get_file_info(fs.FileSelector(f"{BUCKET}/release")) if f.type == fs.FileType.Directory)
    path = f"{releases[-1]}/theme=places/type=place"
    print(f"  Overture: {path}", file=sys.stderr)
    b = lambda k: pc.field("bbox", k)
    f = (b("xmin") > SRB[0]) & (b("ymin") > SRB[1]) & (b("xmax") < SRB[2]) & (b("ymax") < SRB[3])
    return ds.dataset(path, filesystem=s3, format="parquet").to_table(
        filter=f, columns=["names", "brand", "taxonomy", "confidence", "addresses", "operating_status", "bbox"]).to_pylist()


def parse(rows: list[dict]) -> list[dict]:
    out = []
    for r in rows:
        a = (r["addresses"] or [{}])[0]
        if a.get("country") != "RS" or r["operating_status"] == "permanently_closed":
            continue
        name = ((r["names"] or {}).get("primary") or "").strip()
        kind = (r["taxonomy"] or {}).get("primary")
        if not name or kind not in NAMED_TYPES or _NOT_SHOP.search(fold(name)):
            continue
        b = r["bbox"]
        out.append({"name": name, "brand": (((r["brand"] or {}).get("names") or {}).get("primary") or ""), "type": kind,
                    "conf": r["confidence"], "address": a.get("freeform") or "", "city": a.get("locality") or "",
                    "lat": round((b["ymin"] + b["ymax"]) / 2, 6), "lon": round((b["xmin"] + b["xmax"]) / 2, 6)})
    return sorted(out, key=lambda p: (-p["conf"], p["name"], p["lat"]))


def supplement(places: list[dict], stores: list[dict], others: list[dict], chain_of,
               complete=frozenset()) -> tuple[list[dict], list[dict]]:
    """Vrati (nove radnje lanaca, nove samostalne radnje). [complete] = lanci sa potpunim zvaničnim spiskom."""
    by_chain: dict[str, list] = {}
    for s in stores:
        by_chain.setdefault(s["chain"], []).append(s)
    near = Near(others)
    any_store = Near(stores)
    add_c, add_o = [], []
    for p in places:
        slug = chain_of({"name": p["name"]}) or (p["brand"] and chain_of({"name": p["brand"]}))
        base = {k: p[k] for k in ("name", "address", "city", "lat", "lon")}
        if slug and p["type"] in CHAIN_TYPES:
            if slug in complete or p["conf"] < .77 or any(dist_m(p["lat"], p["lon"], s["lat"], s["lon"]) < 400 for s in by_chain.get(slug, [])):
                continue
            s = {"chain": slug, "format": match_format(slug, {"name": p["name"], "brand": p["brand"]}), **base, "osm_id": None}
            by_chain.setdefault(slug, []).append(s)
            add_c.append(s)
            continue
        kind, least, must = TYPES.get(p["type"], (None, 2, ""))
        named = kind_of(p["name"])
        if named == "kuca":
            continue
        if not (named and p["conf"] >= NAMED_CONF) and (p["conf"] < least or not re.search(must, fold(p["name"]))):
            continue
        kind = named or kind
        s = {"kind": kind, **base}
        if any(same_shop(s, o, dist_m(s["lat"], s["lon"], o["lat"], o["lon"])) for o in near.within(s["lat"], s["lon"], 250)):
            continue
        if any(same_shop(s, {"kind": "", "name": o["name"]}, 100) for o in any_store.within(s["lat"], s["lon"], 250)):
            continue
        near.add(s)
        add_o.append(s)
    return add_c, add_o


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--chains", default="data/chains.json")
    ap.add_argument("--sources", default="data/sources.json")
    ap.add_argument("-s", "--stores", default="data/stores.json")
    ap.add_argument("-o", "--others", default="data/stores_other.json")
    ap.add_argument("--official", default="data/stores_official.json")
    a = ap.parse_args(argv)
    official = Path(a.official)
    complete = set(json.loads(official.read_text("utf-8")).get("complete", [])) if official.exists() else set()
    m = _matcher(known_chains(Path(a.chains), Path(a.sources)))
    stores, others = (json.loads(Path(p).read_text("utf-8")) for p in (a.stores, a.others))
    c, o = supplement(parse(fetch()), stores, others, lambda t: match_chain(t, m), complete)
    stores = sorted(stores + c, key=lambda s: (s["chain"], s["city"], s["name"]))
    Path(a.stores).write_text(json.dumps(stores, ensure_ascii=False, indent=0), "utf-8")
    Path(a.others).write_text(json.dumps(sort(others + o), ensure_ascii=False, indent=0), "utf-8")
    print(f"  Overture: +{len(c)} radnji lanaca, +{len(o)} ostalih", file=sys.stderr)


if __name__ == "__main__":
    main()
