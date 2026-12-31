import io
import json
import sqlite3

import pytest

from cene.build_db import build, search_text
from cene.columns import is_price_list, map_columns
from cene.ingest_gov import Chain, Row, current, latest, parse_csv
from cene.parse import parse_date, parse_price, product_key
from cene.text import fold

# isečci pravih fajlova (zaglavlja doslovno kako ih lanci objavljuju)
MAXI = """﻿KATEGORIJA;NAZIV KATEGORIJE;Naziv proizvoda;Robna marka;Barkod proizvoda;Jedinica mere;Naziv trgovca - formata;Datum cenovnika;Redovna cena;Cena po jedinici mere;Snižena cena;Datum početka sniženja;Datum kraja sniženja;Stopa PDV;VRSTA_CENOVNIKA
2;Bezalkoholna pića, kafa, čaj;Prolom voda NG Planinka 0,5l;Prolom;8600169600046;lit;Maxi;01-09-2026;57.99;57.99;;;;20;MESECNI_PRESEK
2;Bezalkoholna pića, kafa, čaj;Prolom voda NG Planinka 0,5l;Prolom;8600169600046;lit;Mega Maxi;01-09-2026;57.99;57.99;49.99;10-10-2026;20-10-2026;20;MESECNI_PRESEK
"""

LIDL = """KATEGORIJA;NAZIV KATEGORIJE;Naziv proizvoda;Robna marka;Barkod proizvoda;Jedinica mere;Naziv trgovca – formata;Datum cenovnika;Redovna cena;Cena po jedinici mere;Snižena cena;Datum početka sniženja;Datum kraja sniženja;Stopa PDV;VRSTA_CENOVNIKA
1;Mleko, mlečni i mešoviti proizvodi, jaja;Ml. dezert na bazi sira sa jog. SK1 500g;Milbona;4056489515999;kg;Lidl Srbija KD;15-10-2026;269.99;539.98;;;;20;VAZECI_CENOVNIK
"""

# Proleter: dva mesečna preseka; kefir 500 g postoji samo u starom preseku (povučen)
PROLETER = """﻿KATEGORIJA;NAZIV KATEGORIJE;Naziv proizvoda;Robna marka;Barkod proizvoda;Jedinica mere;Naziv trgovca – formata;Datum cenovnika;Redovna cena;Cena po jedinici mere;Snižena cena;Datum početka sniženja;Datum kraja sniženja;Stopa PDV;VRSTA_CENOVNIKA
1;Mleko, mlečni i mešoviti proizvodi, jaja;Balans + Kefir 2,8% IMLEK PET 500 g;RM NIJE DEFINISANA;8601500134435;KOM;Metalac Proleter d.o.o.;01-09-2026;99.99;199.98;;;;10;MESECNI_PRESEK
2;Bezalkoholna pića, kafa, čaj;Voda Prolom PET 500 ml;RM NIJE DEFINISANA;8600169600046;KOM;Metalac Proleter d.o.o.;01-09-2026;62.00;124.00;;;;20;MESECNI_PRESEK
2;Bezalkoholna pića, kafa, čaj;Voda Prolom PET 500 ml;RM NIJE DEFINISANA;8600169600046;KOM;Metalac Proleter d.o.o.;01-10-2026;65.00;130.00;;;;20;MESECNI_PRESEK
"""

LILLY_HEADER = ("KATEGORIJA;NAZIV_KATEGORIJE;NAZIV_PROIZVODA;ROBNA_MARKA;BARKOD;JEDINICA_MERE;NAZIV_TRGOVCA;"
                "DATUM_CENOVNIKA;REDOVNA_CENA;CENA_PO_JM;SNIZENA_CENA;DATUM_POCETKA_SNIZENJA;"
                "DATUM_KRAJA_SNIZENJA;STOPA_PDV;VRSTA_CENOVNIKA")

MAXI_C = Chain("maxi", "Maxi", "#E30613")
LIDL_C = Chain("lidl", "Lidl", "#0050AA")
PROL_C = Chain("proleter", "Proleter", "#2E7D32")


def rows(text, chain):
    f = io.StringIO(text.lstrip("﻿"), newline="")
    return current(parse_csv(f, chain))


def test_header_variants():
    for h in (MAXI.splitlines()[0], LIDL.splitlines()[0], LILLY_HEADER):
        cols = map_columns(h.lstrip("﻿").split(";"))
        assert {"name", "ean", "format", "price", "unit_price", "sale_price", "sale_from", "sale_to",
                "date", "kind"} <= cols.keys(), h
        assert cols["price"] == 8 and cols["sale_price"] == 10 and cols["sale_from"] == 11
    assert not is_price_list(["Naziv", "Adresa", "Grad"])


def test_values():
    assert parse_price("1.299,99") == 1299.99
    assert parse_price("1299.99") == 1299.99
    assert parse_price("57,99 din") == 57.99
    assert parse_price("") is None and parse_price("0") is None
    assert parse_date("01-09-2026") == "2026-09-01"
    assert parse_date("1.9.2026.") == "2026-09-01"
    assert parse_date("31-02-2026") is None
    assert product_key("08600169600046", "maxi") == "8600169600046"
    assert product_key("2000123", "maxi") == "maxi:2000123"          # prekratko -> interna šifra
    assert product_key("2100000012345", "lidl") == "lidl:2100000012345"  # GS1 prefiks 2 -> interno
    assert fold("Mleko ČOKOLADNO đak Млеко") == "mleko cokoladno djak mleko"


def test_sale_and_formats():
    r = rows(MAXI, MAXI_C)
    assert len(r) == 2
    mega = r[("maxi", "Mega Maxi", "8600169600046")]
    assert mega.price == 57.99 and mega.sale_price == 49.99
    assert (mega.sale_from, mega.sale_to) == ("2026-10-10", "2026-10-20")


def test_latest_snapshot_wins_and_delisted_dropped():
    r = rows(PROLETER, PROL_C)
    keys = {k[2] for k in r}
    assert keys == {"8600169600046"}  # kefir nije u poslednjem preseku -> povučen
    assert r[("proleter", "Metalac Proleter d.o.o.", "8600169600046")].price == 65.00


def test_build_merges_by_ean(tmp_path):
    merged = {}
    for text, ch in ((MAXI, MAXI_C), (LIDL, LIDL_C), (PROLETER, PROL_C)):
        latest(rows(text, ch).values(), merged)
    out = tmp_path / "t.sqlite"
    stats = build(merged, [MAXI_C, LIDL_C, PROL_C], out)
    assert stats["products"] == 2 and stats["prices"] == 4 and stats["multi_chain_products"] == 1

    db = sqlite3.connect(out)
    got = db.execute("""SELECT c.slug, f.name, pr.price, pr.sale_price, pr.sale_from FROM products p
                        JOIN prices pr ON pr.product_id = p.id JOIN formats f ON f.id = pr.format_id
                        JOIN chains c ON c.id = f.chain_id WHERE p.ean = '8600169600046'
                        ORDER BY pr.price, f.name""").fetchall()
    assert got == [("maxi", "Maxi", 57.99, None, None),
                   ("maxi", "Mega Maxi", 57.99, 49.99, 20261010),
                   ("proleter", "Metalac Proleter d.o.o.", 65.0, None, None)]
    name, brand, n, search = db.execute(
        "SELECT name, brand, n_chains, search FROM products WHERE ean = '8600169600046'").fetchone()
    assert n == 2 and brand == "Prolom"  # "RM NIJE DEFINISANA" se ne bira kao brend
    # pretraga nalazi proizvod po rečima iz naziva bilo kog lanca, bez dijakritika
    assert {"prolom", "planinka", "voda", "pet", "0,5", "500"} <= set(search.split())
    assert db.execute("SELECT count(*) FROM products WHERE search LIKE '%mlecni%' OR search LIKE '%dezert%'"
                      ).fetchone()[0] == 1


def test_search_text_dedup():
    assert search_text(["Čokolada MILKA 100g", "cokolada milka 100g"]) == "cokolada milka 100g"


def test_osm_store_matching():
    from cene.stores_osm import to_stores
    chains = [Chain("maxi", "Maxi", "#E30613", osm=["Maxi", "Mega Maxi", "Shop&Go"]),
              Chain("dm", "dm", "#002F6C", osm=["dm"]),
              Chain("okov", "Okov", "#F9A825", osm=["Okov"])]
    el = [
        {"type": "node", "id": 1, "lat": 44.8, "lon": 20.4, "tags": {"name": "Mega Maxi", "brand": "Maxi"}},
        {"type": "way", "id": 2, "center": {"lat": 44.7, "lon": 20.5}, "tags": {"name": "Shop&Go"}},
        {"type": "node", "id": 3, "lat": 44.0, "lon": 21.0, "tags": {"name": "Metal plast - DM"}},
        {"type": "node", "id": 4, "lat": 44.0, "lon": 21.0, "tags": {"name": "Novi okov"}},
        {"type": "node", "id": 5, "lat": 43.3, "lon": 21.9, "tags": {"name": "Оков", "addr:city": "Ниш"}},
    ]
    got = {(s["osm_id"], s["chain"], s["format"]) for s in to_stores(el, chains)}
    assert got == {("n1", "maxi", "Mega Maxi"), ("w2", "maxi", "Shop and Go"), ("n5", "okov", None)}


def test_clean_names():
    from cene.names import clean_name, pick_brand, tokens
    milk = ["MLEKO UHT MOJA KRAVICA 2,8%MM 1L TB", "Mleko ster.2.8%mm Moja kravica BPslim 1L",
            "MLEKO UHT 2,8%MM 1L TB KRAVICA", "MLEKO TRAJNO 2.8% TB MOJA KRAVICA 1L IMLEK AD --"]
    brand = pick_brand(["MOJA KRAVICA", "Moja kravica", "RM NIJE DEFINISANA", "Brend"])
    assert brand == "Moja kravica"
    n = clean_name(milk, brand, {"imlek"})
    assert n.startswith("Mleko UHT 2,8%") and n.endswith("1 l"), n
    assert "kravica" not in n.lower() and "BPslim" not in n and " TB" not in n
    # brend se vadi iz naziva, šifra koju piše samo jedan lanac ispada, oblik reči iz „rečeničnog“ naziva
    milka = ["MILKA LILASTIX 112G", "KEKS MILKA LILASTIX 112G MONDELEZ", "Milka Lilastix 112g #20",
             "KEKS CHOCO LILASTIX MILKA 112G"]
    assert clean_name(milka, "Milka", {"mondelez"}) == "Keks lilastix 112 g"
    # reč iz naziva mnogo brendova („voda“) ostaje i kad je deo brenda
    assert clean_name(["PROLOM VODA 0.5L", "VODA PROLOM 0,5L"], "Prolom voda", generic={"voda"}) == "Voda 0,5 l"
    assert clean_name(["Letva za rampu 69x92x4150mm alumin. Nice"], "Nice") == "Letva za rampu 69x92x4150 mm alumin"
    assert clean_name(["HLEB BELI 500G K12 DON DON U"], "Don Don") == "Hleb beli 500 g"
    assert clean_name(["Mesni hleb SK4 500g"], "Pikok") == "Mesni hleb 500 g"
    assert [t.text for t in tokens("BURGIJA SDS 10X160MM 2,8%1L")][-3:] == ["10x160 mm", "2,8%", "1 l"]
    assert pick_brand(["Slatki dar d.o.o"]) == "Slatki dar"
    # kvačice iz naziva pisanog velikim slovima, redosled reči kao kod većine lanaca
    choco = ["MILKA NOISSET 80G27#", "ČOKOLADA MLEČNA NOISETTE MILKA 80G", "Cokolada noisette Milka 80g",
             "ČOKOLADA MILKA NOISETTE 80G", "Milka noisette cokolada 80g"]
    assert clean_name(choco, "Milka") == "Čokolada noisette 80 g"


def test_proleter_official_stores():
    from cene.stores_official import merge, parse_proleter
    # isečak stranice mojproleter.rs/prodajna-mesta (Elementor harmonika)
    page = """<a class="elementor-accordion-title" href="">Prodavnica br. 97 - Čačak</a></div>
<div class="elementor-tab-content"><p><b>Cenovnik koji se primenjuje</b>: Metalac Proleter a.d.<br /><br />Adresa: Bulevar Tanaska Rajića 28/a, Ljubić</p>
<iframe loading="lazy" class="maps" src="about:blank" data-lazy-src="https://www.google.com/maps/embed?pb=!1m18!1m12!1m3!1d2874.75!2d20.366934551316415!3d43.90227644420359!2m3!1f0"></iframe>
<a class="elementor-accordion-title" href="">Prodavnica br. 5 - Gornji Milanovac</a></div>
<div><p>Adresa: Nikole Lunjevice br. 3</p><p>bez mape</p>
<a class="elementor-accordion-title" href="">Prodavnica br. 7 - Gornji Milanovac</a></div>
<div><p>Adresa: Kneza Aleksandra br. 80</p><iframe src="https://www.google.com/maps/embed?pb=!1m18!2d20.46194557738024!3d44.028053628104104!2m3"></iframe>"""
    s = parse_proleter(page)
    assert [x["name"] for x in s] == ["Proleter prodavnica br. 97", "Proleter prodavnica br. 7"]
    assert s[0] == {"chain": "proleter", "format": None, "name": "Proleter prodavnica br. 97",
                    "address": "Bulevar Tanaska Rajića 28/a, Ljubić", "city": "Čačak",
                    "lat": 43.902276, "lon": 20.369235, "osm_id": None}
    osm = [{"chain": "proleter", "city": "", "name": "LM"}, {"chain": "maxi", "city": "", "name": "Maxi"}]
    assert [x["name"] for x in merge(osm, "proleter", s)] == ["Maxi", "Proleter prodavnica br. 7",
                                                               "Proleter prodavnica br. 97"]


def test_shops_without_price_list():
    from cene.stores_other import from_osm
    el = [
        {"type": "node", "id": 1, "lat": 43.9, "lon": 20.35, "tags": {"amenity": "pharmacy"}},
        {"type": "way", "id": 2, "center": {"lat": 43.9001, "lon": 20.35}, "tags": {"amenity": "pharmacy"}},  # ista, zgrada
        {"type": "node", "id": 3, "lat": 43.91, "lon": 20.35, "tags": {"shop": "beverages", "name": "Бор", "name:sr-Latn": "Bor"}},
        {"type": "node", "id": 4, "lat": 43.92, "lon": 20.35, "tags": {"shop": "kiosk"}},
        {"type": "node", "id": 5, "lat": 43.93, "lon": 20.35, "tags": {"shop": "supermarket", "name": "Maxi"}},
        {"type": "node", "id": 6, "lat": 43.94, "lon": 20.35, "tags": {"shop": "books", "name": "Knjižara"}},
        {"type": "node", "id": 7, "lat": 43.95, "lon": 20.35, "tags": {"amenity": "fast_food", "name": "Kod Tanaska"}},
        {"type": "node", "id": 8, "lat": 43.96, "lon": 20.35, "tags": {"amenity": "fast_food"}},
    ]
    assert [(s["kind"], s["name"]) for s in from_osm(el, {"n5"})] == [("apoteka", ""), ("pice", "Bor"), ("brza_hrana", "Kod Tanaska")]


def test_last_good_list_when_shop_site_is_down(tmp_path, monkeypatch):
    from datetime import date
    from cene import ingest_gov
    good = _csv(_line("Keks", "8600000000011", 100, d="30-12-2026"))
    page = {"csv": good}
    monkeypatch.setattr(ingest_gov, "_stream_lines", lambda url: io.StringIO(page["csv"], newline=""))
    src = lambda: [{"org": "Delhaize", "url": "https://x/a.csv", "delimiter": ";"}]
    run = lambda day: ingest_gov.ingest(src(), [MAXI_C], log=lambda m: None, today=day, cache=tmp_path)
    rows_, used, rep = run(date(2026, 12, 30))
    assert len(rows_) == 1 and rep[0]["error"] is None
    # sledećeg dana sajt lanca vraća stranicu umesto cenovnika: važe jučerašnje cene, a greška ostaje u izveštaju
    page["csv"] = "<!DOCTYPE html>\n<p>greška</p>\n"
    again, used2, rep = run(date(2026, 12, 31))
    assert again == rows_ and [c.slug for c in used2] == [c.slug for c in used]
    assert rep[0]["error"] and rep[0]["saved"] == "2026-12-30"
    # posle više od 10 dana stare cene se ne prikazuju kao da važe
    assert run(date(2027, 1, 12))[0] == {}


def test_replaced_file_in_dataset(monkeypatch):
    from cene import discover, ingest_gov
    res = [{"id": "drugi", "format": "csv", "url": "https://x/drugi.csv", "last_modified": "2026-12-31"},
           {"id": "nov", "format": "csv", "url": "https://x/nov.csv", "last_modified": "2026-12-30"},
           {"id": "uputstvo", "format": "csv", "url": "https://x/u.csv", "last_modified": "2026-12-31"}]
    monkeypatch.setattr(ingest_gov, "get_json", lambda u: {"resources": res})
    monkeypatch.setattr(discover, "check_header", lambda u: None if "u.csv" in u else (["x"], ";"))
    src = {"org": "Aksa", "url": "https://x/star.csv", "dataset_id": "d", "resource_id": "star"}
    assert ingest_gov.fresh_url(src, frozenset({"star", "drugi"})) == "https://x/nov.csv"


def test_portal_down_uses_known_address(monkeypatch):
    from cene import ingest_gov
    from cene.http import HttpError
    def blocked(url):
        raise HttpError(f"403 {url}")
    monkeypatch.setattr(ingest_gov, "get_json", blocked)
    src = {"org": "Lidl", "url": "https://www.lidl.rs/c.csv", "dataset_id": "d", "resource_id": "r"}
    assert ingest_gov.fresh_url(src, log=lambda m: None) == "https://www.lidl.rs/c.csv"
    with pytest.raises(HttpError):   # fajl na samom portalu menja adresu, pa stara ne sme da se uzme kao važeća
        ingest_gov.fresh_url({**src, "url": "https://data.gov.rs/s/c.csv"}, log=lambda m: None)


def test_unreachable_shop_stays_on_list():
    from datetime import date
    from cene.discover import keep_unreachable
    aksa = {"org": "Aksa", "resource_id": "a", "url": "https://x"}
    gone = {"org": "Zatvoren", "resource_id": "z", "url": "https://z"}
    lidl = {"org": "Lidl", "resource_id": "l", "url": "https://l"}
    run = lambda prev, day: keep_unreachable([aksa, lidl], [lidl], prev, day, log=lambda m: None)
    first = run([aksa, gone, lidl], date(2026, 12, 30))
    assert first == [{**aksa, "failing_since": "2026-12-30"}]
    assert run(first, date(2027, 1, 20)) == first
    assert run(first, date(2027, 2, 15)) == []


def test_basics_shared_by_all_chains():
    from cene.basics import add_basics, basic_slug
    H, M = "Hleb i peciva", "Mleko, mlečni i mešoviti proizvodi, jaja"
    for n in ("HLEB BELI 500G", "Hleb Sava 500g kesa Klas", "Hleb T-500 URD 500G", "HLEB BELI 0,5KG", "Beli hleb po uredbi 500 g"):
        assert basic_slug(n, H, 65) == "hleb-beli", n
    for n in ("Hleb beli rezani Sava 500g", "Hleb beli seceni Maxi 500g", "Hleb integralni 500g", "Hleb beli T-500 350g",
              "Hleb polubeli 500g", "Dvopek beli 210g", "HLEB BELI KLASNIC"):
        assert basic_slug(n, H, 64) is None, n
    assert basic_slug("Hleb beli 500g", H, 89.99) is None      # skuplji od uredbe: nije taj hleb
    for n, want in {"JAJA A KL M GRUPA POD UZG 10/1 EGGI": "jaja-m-10", "KONZUMNA JAJA L10/1": "jaja-l-10",
                    "Jaja iz podnog uzgoja M 30/ 1 MK8 30kom.": "jaja-m-30", "JAJA 10/1 LGRUPA 63-73GR KLASA A": "jaja-l-10",
                    "JAJA BELA 10/1": None, "Jaja iz sl. uzg. M10/1": None, "JAJA KONZUMNA VEL XL 10/1": None,
                    "PREPELICJA JAJA 12/1": None, "ARO JAJA M VELICINA 6X30": None}.items():
        assert basic_slug(n, M, 450 if "30" in n else 190) == want, n
    # zaostala stavka od pre godinu dana ne sme da postane „najjeftiniji hleb“
    r = lambda name, price: Row(key=name, ean="1", chain="bb", format="f", name=name, brand="", unit="kom", category=H,
                                price=price, unit_price=None, sale_price=None, sale_from=None, sale_to=None, date=None)
    rows_ = {("bb", "f", n): r(n, p) for n, p in (("Hleb T-500 500g A", 65.0), ("Hleb T-500 500g B", 64.0), ("Hleb T-500 500g C", 42.78))}
    assert add_basics(rows_)["bb", "f", "v:hleb-beli"].price == 64.0


def test_popular_products_rank_first():
    from cene.build_db import popularity
    stores = [{"chain": c} for c in ["maxi"] * 100 + ["idea"] * 50 + ["dm"] * 40]
    milk, shampoo = 1, 2
    chains = [{"maxi", "idea"}, {"maxi"}, {"dm", "maxi"}] + [{"maxi", "idea"}] * 20 + [{"dm", "maxi", "idea"}] * 20
    pop = popularity(chains, [milk, milk, shampoo] + [milk] * 20 + [shampoo] * 20, [0, 300, None] + [None] * 40, stores)
    assert pop[0] > pop[1] and pop[0] > pop[2]
    assert all(0 <= p <= 1000 for p in pop)


def test_readable_drink_names():
    from cene.names import clean_name, pick_brand
    assert clean_name(["0,33L pivo svetlo NB", "Pivo svetlo 0.33l nb"]).startswith("Pivo svetlo")
    assert "nepovratna flaša" in clean_name(["Pivo svetlo 0.33l nb"])
    assert "limenka" in clean_name(["Pivo 0.5l can"])
    assert clean_name(["Pelene NB 27 kom"]).lower().find("flaša") == -1
    assert "m.m" not in clean_name(["Mleko 2,8%mm 1l"])
    assert pick_brand(["ZAJECARSKO", "Zajecarsko"]) == "Zaječarsko"
    assert pick_brand(["Sumadija", "Sumadija", "Šumadija"]) == "Šumadija"


def test_kind_from_name():
    from cene.stores_other import from_osm, kind_of
    for name, kind in (("Diskont pića Bor", "pice"), ("Подрум пића", "pice"), ("Vinoteka Teroar", "pice"), ("Pekara kod Žike", "pekara"),
                       ("Месара Марина", "mesara"), ("Poljoprivredna apoteka Agro", "kuca"), ("Piljara Šilja", "voce"),
                       ("Diskont Vlada", None), ("Svet laminata", None), ("Pekarska oprema", None), ("Mesarić komerc", None),
                       ("Roštilj Ban", "brza_hrana"), ("Пицерија Римини", "brza_hrana"), ("Mesara i roštilj", "mesara"), ("Restoran Lovac", None)):
        assert kind_of(name) == kind, name
    # u OSM-u je „prodavnica“, a po imenu diskont pića
    el = [{"type": "node", "id": 1, "lat": 43.9, "lon": 20.35, "tags": {"shop": "convenience", "name": "Diskont pića Bor"}}]
    assert from_osm(el, set())[0]["kind"] == "pice"


def test_new_publisher_gets_its_shops(tmp_path):
    from cene.ingest_gov import known_chains
    from cene.stores_osm import to_stores
    (tmp_path / "c.json").write_text('[{"slug": "maxi", "name": "Maxi", "color": "#f00", "match": "delhaize", "osm": ["Maxi"]}]', "utf-8")
    (tmp_path / "s.json").write_text(json.dumps([{"org": "Delhaize Serbia"}, {"org": "KONOVO DOO"}, {"org": "IKEA Srbija d.o.o. Beograd"}]), "utf-8")
    ch = known_chains(tmp_path / "c.json", tmp_path / "s.json")
    assert [(c.name, c.osm) for c in ch] == [("Maxi", ["Maxi"]), ("IKEA Srbija", ["IKEA"]), ("Konovo", ["Konovo"])]
    el = [{"type": "node", "id": 1, "lat": 44, "lon": 20, "tags": {"name": "Konovo 3"}}]
    assert [s["chain"] for s in to_stores(el, ch)] == ["konovo"]


def test_same_shop_names():
    from cene.stores_other import words
    assert words("Apoteka Filly Farm") == words("Fili") and words("Belladonna") == words("Апотека Беладона")
    assert not words("Apoteka Dr.Max") & words("Apoteka dr Petrović")


def test_address_parsing():
    from cene.geocode import split_address, street_score, street_words
    assert split_address("Bulevar Tanaska Rajića 28/a") == (["bulevar", "tanaska", "rajica"], 28, "a")
    assert split_address("Bulevar Dr. Zorana Đinđića broj 31, lok. 5, Niš")[1:] == (31, "")
    assert split_address("ul. 7.juli br.1, Babušnica") == (["7", "juli"], 1, "")
    assert split_address("8. mart 5") == (["8", "mart"], 5, "")
    assert split_address("Trbušani BB")[1] is None
    same = lambda a, b: street_score(street_words(a), street_words(b))
    assert same("V.N.Velimirovića", "Владике Николаја Велимировића") > .9
    assert same("Kralja Petra I", "Краља Петра Првог") > .9
    assert same("Kralja Petra I", "Краља Петра Другог") == 0


class FakeOverpass:
    """Čačak: dva broja u Bulevaru, dve ulice sa istim prezimenom."""
    def __init__(self):
        self.calls = 0

    def __call__(self, q):
        self.calls += 1
        if "place" in q:
            return json.dumps({"elements": [{"lat": 43.891, "lon": 20.35, "tags": {"place": "city", "name": "Чачак"}},
                                            {"lat": 43.97, "lon": 20.42, "tags": {"place": "village", "name": "Прељина"}}]}).encode()
        return "\n".join(["Булевар Танаска Рајића\t5\t43.90257\t20.35613", "Булевар Танаска Рајића\t24\t43.9022\t20.3684",
                          "Булевар Танаска Рајића\t28/а\t43.90232\t20.36908",
                          "Милоша Обилића\t1\t43.88\t20.33", "Стевана Обилића\t1\t43.89\t20.34"]).encode()


def test_geocode_and_official_shops(tmp_path):
    from cene.geocode import Geocoder
    from cene.stores_official import add_pharmacies, drop_aliases, place_by_address
    over = FakeOverpass()
    geo = Geocoder(tmp_path / "g.json", over)
    # mapa na sajtu Proletera za br. 98 pokazuje 3 km dalje od adrese
    s = [{"city": "Čačak", "address": "Bulevar Tanaska Rajića 5", "lat": 43.9018, "lon": 20.394, "name": "98"}]
    assert place_by_address(s, geo) == 1 and (s[0]["lat"], s[0]["lon"]) == (43.90257, 20.35613)
    lm = [{"kind": "market", "name": n, "lat": 43.9026, "lon": 20.3565} for n in ("LM", "Lena")]
    assert [o["name"] for o in drop_aliases(lm, "proleter", s)] == ["Lena"]  # LM je taj isti Proleter
    items = [{"name": n, "address": a, "city": "Čačak"} for n, a in (
        ("Apoteka MedicPharm", "Bulevar Tanaska Rajića 24"), ("Apoteka BENU", "Bulevar Tanaska Rajića 28a"),
        ("Apoteka Nejasna", "Obilićeva 1"))] + [{"name": "Apoteka Selo", "address": "Preljina bb", "city": "Preljina"}]
    stores, others = [], [{"kind": "apoteka", "name": "", "address": "", "city": "", "lat": 43.9023, "lon": 20.3685}]
    got = add_pharmacies(items, stores, others, geo, lambda t: "benu" if "BENU" in t["name"] else None)
    assert got == (1, 1, 1)  # BENU, seoska; „Obilićeva 1“ može biti dve ulice, pa se ne pogađa
    assert stores[0]["chain"] == "benu" and stores[0]["lat"] == 43.90232
    # bezimena apoteka iz OSM-a dobija ime i ostaje na svom mestu
    assert [(o["name"], o["lat"]) for o in others] == [("Apoteka MedicPharm", 43.9023), ("Apoteka Selo", 43.97)]
    n = over.calls
    geo2 = Geocoder(tmp_path / "g.json", over)
    geo2.resolve([(p["city"], p["address"], None) for p in items])
    assert over.calls == n  # sve iz keša


def test_shop_lists_from_chain_sites():
    from cene import chain_lists as cl
    page = cl.squash("""<article data-okrug="Moravički" data-mesto="Čačak" data-sifra="97"> <h3>D97 Čačak</h3>
      <p class="nsbmc-adresa">Milenka Nikšića 82</p></article>""")
    assert cl.matijevic(page) == [{"city": "Čačak", "address": "Milenka Nikšića 82"}]
    k = cl.kengur(json.dumps({"prodavnice": [{"grad": "Čačak", "adresa": "Nikole Tesle 11", "objekat": "BIG Čačak",
                                              "lat": 43.889366, "lng": 20.370568}]}))
    assert k == [{"city": "Čačak", "address": "Nikole Tesle 11", "place": "BIG Čačak", "lat": 43.889366, "lon": 20.370568}]
    s = cl.svetofor("<h2>Наши маркети</h2><h2>Чачак 2</h2><li>Владике Николаја Велимировића 38</li><h2>Крагујевац</h2>"
                    "<li>Крагујевац, Косовска 8А</li><li>телефон 034/2100060</li><h2>Нови Сад-Футог</h2>"
                    "<li>Нови Сад-Футог Вука Караџића 3</li><p>Изнајмљивање простора</p>")
    assert [(x["city"], x["address"]) for x in s][:2] == [("Čačak", "Vladike Nikolaja Velimirovića 38"), ("Kragujevac", "Kosovska 8A")]
    assert s[2]["city"] == "Novi Sad, Futog"
    e = cl.europrom("<p>KONTAKT</p><p>office@x.rs</p><p>014/351</p><span>КОСЈЕРИЋ</span><b>Милеве Косовац бб</b><b>031/784-250</b>"
                    "<span>ДИВЦИ</span><b>Село Дивци бб</b><b>014/274-656</b><span>ЈАДАР</span><b>Карађорђева 19, Ваљево</b><b>014/225-280</b>")
    assert [(x["city"], x["address"], x.get("alt")) for x in e][-3:] == [
        ("Kosjerić", "Mileve Kosovac bb", "Valjevo"), ("Divci", "Selo Divci bb", "Valjevo"), ("Valjevo", "Karađorđeva 19", "Valjevo")]
    m = cl.maxi(json.dumps({"data": {"storeSearchJSON": {"stores": [
        {"localizedName": n, "groceryStoreType": t, "address": {"town": "Čačak", "line1": "Prvomajska 1"},
         "geoPoint": {"latitude": 43.88, "longitude": 20.34}} for n, t in (("Prodavnica 471", "MAXI"), ("272 Oplenac", "SHOPNGO"), ("Profi 016", "MAXI"))]}}}))
    assert [(x["format"], x["name"]) for x in m] == [("Maxi", "Maxi"), ("Shop and Go", "Shop&Go"), ("Profi", "Profi")]
    u = '{\\"status\\":1,\\"sr_name\\":\\"MP1\\",\\"address\\":\\"Temerinska 180\\",\\"grad\\":\\"Novi Sad\\",\\"lon\\":\\"19.84\\",\\"lat\\":\\"45.27\\"}'
    assert cl.univerexport(u) == [{"city": "Novi Sad", "address": "Temerinska 180", "lat": 45.27, "lon": 19.84}]
    assert cl.gomex("SVETOZARA MARKOVIĆA BR. 17-19|32000 ČAČAK\nJNA 12|KOVIN") == [
        {"city": "Čačak", "address": "Svetozara Markovića 17-19"}, {"city": "Kovin", "address": "JNA 12"}]
    # tačka van Srbije ili bez broja se ne prima
    assert "lat" not in cl.shop("Vranje", "X 1", "0", "0") and "lat" not in cl.shop("Vranje", "X 1", None, None)


def test_mall_tenants():
    from cene import chain_lists as cl
    assert cl.mall_address("<p>poruka u nastavku.</p><p>BIG Čačak – Nikole Tesle 11, 32000 Čačak</p><p>bigcacak@big-cee.com</p>"
                           "<p>BIG CEE SERBIA – Airport City Omladinskih brigada 88v, Novi Beograd</p>") == ("BIG Čačak", "Nikole Tesle 11", "Čačak")
    names = [("lilly", "lilly"), ("metro", "metro"), ("maxi", "maxi"), ("dm", "dm")]
    got = [cl.tenant_chain(t, "Novi Sad BIG Novi Sad", names) for t in
           ("Lilly Drogerie Novi Sad", "Metro obuća Novi Sad", "Maxi Novi Sad", "DM Novi Sad", "Maximon Novi Sad")]
    assert got == ["lilly", None, "maxi", "dm", None]


def test_official_list_and_map(tmp_path):
    from cene.geocode import Geocoder
    from cene.stores_official import locate, prepare
    geo = Geocoder(tmp_path / "g.json", FakeOverpass())
    osm = lambda name, lat, lon, addr="": {"chain": "x", "format": None, "name": name, "address": addr, "city": "", "lat": lat,
                                           "lon": lon, "osm_id": name}
    known = [osm("ista", 43.9027, 20.3565), osm("zatvorena", 43.95, 20.40)]
    spisak = lambda: [{"city": "Čačak", "address": "Bulevar Tanaska Rajića 5"},           # mapa je već ima 30 m dalje
                      {"city": "Čačak", "address": "Bulevar Tanaska Rajića 24", "lat": 43.6, "lon": 19.9},  # sajt pokazuje drugi grad
                      {"city": "Čačak", "address": "Bulevar Tanaska Rajića 60"}]          # broja nema u registru: ista ulica
    items = spisak()
    geo.resolve(prepare(items, geo), rough=True)
    placed, st = locate(items, known, geo)
    assert [s.get("osm_id") for s in placed] == ["ista", None, None] and placed[0]["lat"] == 43.9027
    assert abs(placed[1]["lat"] - 43.9) < .02 and abs(placed[2]["lat"] - 43.9) < .02
    assert [k["name"] for k in st["closed"]] == ["zatvorena"] and not st["lost"]
    # nepotpun spisak ne zatvara radnje; nenađena adresa u istom gradu isto
    assert len(locate(spisak(), known, geo, full=False)[0]) == 4
    items = spisak() + [{"city": "Čačak", "address": "Zelena pijaca"}]
    geo.resolve(prepare(items, geo), rough=True)
    placed, st = locate(items, known, geo)
    assert len(st["lost"]) == 1 and st["kept"] == 1 and len(placed) == 4


def test_pharmacy_list():
    from cene.pharmacies import parse
    head = {"A": "Rb", "C": "Mesto gde se nalazi apoteka", "E": "NAZIV", "F": "Adresa", "H": "Ogranak apoteke", "I": "Adresa ogranka"}
    got = parse([{"A": "Spisak privatnih apoteka"}, head,
                 {"C": "Čačak ", "E": 'Apoteka privatna praksa "MedicPharm"', "F": "Bulevar Tanaska Rajića 24"},
                 {"C": "Čačak", "E": 'Apotekarska ustanova "APTK.RS"', "H": "Maelia #41", "I": "Svetozara Markovića broj 43"},
                 {"C": "Čačak", "E": 'Apotekarska ustanova "Oaza zdravlja"', "H": 'Ogranak Apoteka "Vidaković"', "I": "Gradsko Šetalište 61"},
                 {"C": "Čačak"}])
    assert [(p["name"], p["address"], p["city"]) for p in got] == [
        ("Apoteka MedicPharm", "Bulevar Tanaska Rajića 24", "Čačak"), ("Apoteka Maelia", "Svetozara Markovića 43", "Čačak"),
        ("Apoteka Vidaković", "Gradsko Šetalište 61", "Čačak")]


def test_overture_supplement():
    from cene.stores_overture import supplement
    p = lambda name, type, conf, lat: {"name": name, "brand": "", "type": type, "conf": conf, "address": "", "city": "", "lat": lat, "lon": 20.35}
    c, o = supplement(
        [p("Svetofor Ljubić", "grocery_store", .85, 43.90), p("Svetofor", "grocery_store", .8, 43.901), p("Soccerbet", "grocery_store", .95, 43.95),
         p("Diskont pića Bor", "liquor_store", .9, 43.96), p("Diskont Lipa", "liquor_store", .5, 43.97), p("Apoteka Iva", "pharmacy", .9, 43.98),
         p("Kod Tanaska", "fast_food_restaurant", .77, 43.85), p("Roštilj Ban", "restaurant", .65, 43.86), p("Restoran Lovac", "restaurant", .9, 43.87)],
        [], [{"kind": "apoteka", "name": "Iva", "lat": 43.981, "lon": 20.35}],
        lambda t: "beltorg" if t["name"].startswith("Svetofor") else None)
    assert [s["name"] for s in c] == ["Svetofor Ljubić"]
    assert [(s["kind"], s["name"]) for s in o] == [("pice", "Diskont pića Bor"), ("brza_hrana", "Kod Tanaska"), ("brza_hrana", "Roštilj Ban")]
    # lanac sa potpunim spiskom: radnja koje na spisku nema je zatvorena
    assert supplement([p("Svetofor", "grocery_store", .9, 43.90)], [], [], lambda t: "beltorg", {"beltorg"}) == ([], [])


HEAD = LILLY_HEADER


def _csv(*lines):
    return "\n".join([HEAD, *lines]) + "\n"


def _line(name, ean, price, kind="VAZECI_CENOVNIK", d="30-12-2026", unit="KOM", cat="Slatki konditori", per="", sale=";;",
          fmt="Prodavnica"):
    return f"11;{cat};{name};X;{ean};{unit};{fmt};{d};{price};{per};{sale};20;{kind}"


def test_valid_list_replaces_monthly_snapshot():
    # u preseku od 1. decembra je i „Keks“, u današnjem važećem cenovniku ga nema -> više se ne prodaje
    snap = [_line(n, e, 100, "MESECNI_PRESEK", "01-12-2026") for n, e in (("Keks", "8600000000011"), ("Sok", "8600000000028"))]
    r = rows(_csv(*snap, _line("Sok", "8600000000028", 120)), MAXI_C)
    assert {k[2]: v.price for k, v in r.items()} == {"8600000000028": 120}
    # Lilly u važeći piše samo izmene: ostatak ostaje iz preseka
    snap = [_line(f"P{i}", f"86000000001{i:02d}", 100, "MESECNI_PRESEK", "01-12-2026") for i in range(10)]
    r = rows(_csv(*snap, _line("P1", "8600000000101", 90)), MAXI_C)
    assert len(r) == 10 and r[("maxi", "Prodavnica", "8600000000101")].price == 90


def test_no_barcode_and_excel_barcode():
    r = rows(_csv(_line("SVINJSKI BUT BK", "0000000000000", 599, unit="kg", cat="Sveže i prerađeno meso"),
                  _line("Voda", "8,60E+12", 99), _line("Sok", "8,60E+12", 199)), MAXI_C)
    assert len(r) == 3 and all(k[2].startswith("x:") for k in r)  # nijedan ne nestaje i ne spaja se s drugim


def test_fake_sales_dropped():
    from datetime import date

    from cene.ingest_gov import clean_sale
    day = date(2026, 12, 30)
    r = list(rows(_csv(_line("A", "8600000000011", "94.99", sale="99.99;01-01-2021;"),   # „akcija“ skuplja od cene
                       _line("B", "8600000000028", "100", sale="80;01-01-2021;"),         # bez kraja, od 2021.
                       _line("C", "8600000000035", "100", sale="80;15-12-2026;10-01-2027")), MAXI_C).values())
    assert [clean_sale(x, day).sale_price for x in r] == [None, None, 80]


def test_stale_list_dropped():
    from datetime import date

    from cene.ingest_gov import drop_stale
    r = rows(_csv(_line("A", "8600000000011", 1, d="17-09-2026", fmt="Stara"),
                  _line("A", "8600000000011", 1, fmt="Nova")), MAXI_C)
    kept, old = drop_stale(r, date(2026, 12, 30))
    assert {k[1] for k in kept} == {"Nova"} and old == {"maxi / Stara": "2026-09-17"}


def test_produce_compared_between_chains():
    from cene.ingest_gov import merge_produce
    from cene.produce import produce_slug
    veg = "Sveže voće i povrće"
    slug = lambda n, unit="kg", p=100.0, per=100.0: produce_slug(n, veg, unit, p, per)
    assert slug("BANANA") == slug("Banane, rinfuz 1kg", "kom.") == slug("SVEŽE VOĆE BANANA") == "banana"
    assert slug("KROMPIR BELI --") == slug("beli krompir RF") == "krompir-beli"
    for other in ("BANANA II KLASA", "Bio banana", "BANANA KUTIJA", "LIMUN 500G", "LIMUN MREŽICA", "KROMPIR BELI 2KG",
                  "JABUKA PINK LADY", "LUK BANANA SHALOT KG"):
        assert slug(other) is None, other
    assert slug("ANANAS") is None and slug("LIMUN", "kom") is None and slug("LIMUN", per=250.0) is None
    r = {}
    for ch, name, ean in ((MAXI_C, "Krompir beli", "2821558"), (LIDL_C, "Krompir beli, rinfuz 1kg", "0000000000000")):
        r.update(rows(_csv(_line(name, ean, 110, unit="kg", cat=veg, per=110)), ch))
    # dve različite „banane“ u istom cenovniku: ne zna se koja je prava, pa se ne porede
    r.update(rows(_csv(_line("BANANA KG", "2807980000000", 149, unit="kg", cat=veg, per=149),
                       _line("BANANA#KG", "2823190000005", 269, unit="kg", cat=veg, per=269)), PROL_C))
    keys = sorted(k[2] for k in merge_produce(r, 12))
    assert keys == ["proleter:2807980000000", "proleter:2823190000005", "v:krompir-beli", "v:krompir-beli"]
    # letnje voće se u decembru ne poredi (u cenovniku je ostala stara cena)
    r = rows(_csv(_line("LUBENICA", "2807980000001", 19.99, unit="kg", cat=veg, per=19.99)), MAXI_C)
    assert [k[2] for k in merge_produce(r, 12)] == ["maxi:2807980000001"]
    assert [k[2] for k in merge_produce(r, 7)] == ["v:lubenica"]


def test_piece_and_box_with_same_barcode_split():
    from cene.ingest_gov import split_mismatched
    r = {}
    for ch, name, price in ((MAXI_C, "Fanta 0,25l", 67), (LIDL_C, "FANTA 0.25L", 69), (PROL_C, "0.25L FANTA-24Kom", 1455)):
        r.update(rows(_csv(_line(name, "5449000282934", price)), ch))
    out, n = split_mismatched(r)
    assert n == 1 and sorted(k[2] for k in out) == ["5449000282934", "5449000282934", "proleter:5449000282934"]


def test_per_store_lists_collapse_to_usual_price():
    from cene.ingest_gov import collapse_stores
    lines = [_line("Aspirin", "8600000000011", 30 if i == 0 else 300, fmt=f"Apoteka {i}") for i in range(25)]
    out = collapse_stores(rows(_csv(*lines), MAXI_C))
    assert [(k[1], v.price) for k, v in out.items()] == [("najčešća cena", 300)]


def test_category_names():
    from cene.categories import category_name
    assert category_name("МЛЕКО, МЛЕЧНИ") == "Млеко, млечни"  # nepotpun naziv ostaje kako je
    assert category_name("BEZALKOHOLNA PICA, KAFA, CAJ") == "Bezalkoholna pića, kafa, čaj"
    assert category_name("ALATI") == "Alati" and category_name("") == ""
