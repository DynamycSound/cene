import io
import sqlite3

from cene.build_db import build, search_text
from cene.columns import is_price_list, map_columns
from cene.ingest_gov import Chain, current, latest, parse_csv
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
                    "lat": 43.902276, "lon": 20.366935, "osm_id": None}
    osm = [{"chain": "proleter", "city": "", "name": "LM"}, {"chain": "maxi", "city": "", "name": "Maxi"}]
    assert [x["name"] for x in merge(osm, "proleter", s)] == ["Maxi", "Proleter prodavnica br. 7",
                                                               "Proleter prodavnica br. 97"]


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
