"""Skida cenovnike sa liste iz discover.py i vraća trenutne cene po (lanac, format, proizvod)."""
from __future__ import annotations

import csv
import gzip
import io
import json
import re
import sys
import time
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field, fields, replace
from datetime import date, timedelta
from pathlib import Path
from statistics import median
from zlib import crc32

from .basics import add_basics
from .columns import map_columns, sniff_delimiter
from .http import UA, HttpError, get_json
from .parse import parse_date, parse_price, product_key
from .produce import in_season, produce_slug
from .text import fold

csv.field_size_limit(10_000_000)


@dataclass
class Row:
    key: str            # ključ proizvoda (EAN ili "lanac:šifra")
    ean: str
    chain: str          # slug lanca
    format: str         # "Mega Maxi", "Lidl Srbija KD", "MIRIJEVO PRODAVNICA 39"...
    name: str
    brand: str
    unit: str
    category: str
    price: float
    unit_price: float | None
    sale_price: float | None
    sale_from: str | None
    sale_to: str | None
    date: str | None
    snapshot: bool = False   # red iz mesečnog preseka (VRSTA_CENOVNIKA = MESECNI...)
    url: str | None = None
    image: str | None = None
    produce: str | None = None   # voće/povrće na kilogram koje je isto u svim lancima („krompir-beli“)


@dataclass
class Chain:
    slug: str
    name: str
    color: str
    kind: str = "gov"
    match: str | None = None
    osm: list[str] = field(default_factory=list)
    url: str | None = None
    search_url: str | None = None


def load_chains(path: Path) -> list[Chain]:
    return [Chain(**{k: v for k, v in c.items()}) for c in json.loads(path.read_text("utf-8"))]


def slugify(s: str) -> str:
    s = fold(s)
    s = re.sub(r"\b(d ?o ?o|doo|d\.o\.o|ad|pr|preduzece|drustvo|za|i|trgovinu|usluge|proizvodnju|promet)\b", " ", s)
    s = re.sub(r"[^a-z0-9]+", "-", s).strip("-")
    return s[:40] or "nepoznat"


def chain_for_org(org: str, chains: list[Chain]) -> Chain:
    for c in chains:
        if c.match and re.search(c.match, org, re.I):
            return c
    # nepoznat trgovac: automatski unos, da novi lanci na portalu odmah rade
    name = re.sub(r"\s+(d\.?o\.?o\.?|doo|DOO)\b.*$", "", org, flags=re.I).strip() or org
    if name == name.upper():
        name = " ".join(w if len(w) <= 2 else w.capitalize() for w in name.split())
    # ime sa table: „IKEA Srbija“ je na radnji „IKEA“; prekratko ime bi pokupilo i tuđe radnje
    sign = re.sub(r"\s+(srbija|serbia|beograd|export|promet|company)\b.*$", "", name, flags=re.I)
    return Chain(slug=slugify(org), name=name[:40], color="#607D8B", osm=[sign] if len(fold(sign)) >= 4 else [])


def known_chains(chains: Path, sources: Path) -> list[Chain]:
    """Lanci iz chains.json i svi novi trgovci koji su počeli da objavljuju cenovnik, da i njihove radnje dobiju cene na mapi."""
    out = load_chains(chains)
    slugs = {c.slug for c in out}
    for org in sorted({s["org"] for s in json.loads(sources.read_text("utf-8"))} if sources.exists() else ()):
        c = chain_for_org(org, out)
        if c.slug not in slugs:
            slugs.add(c.slug)
            out.append(c)
    return out


def _stream_lines(url: str, timeout: float = 90):
    url = urllib.parse.quote(url.strip(), safe=":/?&=%#+@;,~!$*'()[]")
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    for attempt in range(3):  # sajt lanca ume da zapne; bez ponavljanja bi ceo lanac tog dana ispao iz baze
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read()  # fajlovi su do ~60 MB; dekodiranje celog fajla je pouzdanije od streaming-a
            break
        except OSError as e:
            if attempt == 2 or getattr(e, "code", None) in (400, 401, 403, 404, 410):
                raise
            time.sleep(5 * (attempt + 1))
    if raw.startswith(b"\xef\xbb\xbf"):
        raw = raw[3:]
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        text = raw.decode("cp1250", errors="replace")
    # neki izvozi imaju NUL bajtove (popuna polja) koje csv modul odbija
    return io.StringIO(text.replace("\x00", ""), newline="")


def fresh_url(src: dict, known: frozenset[str] = frozenset(), log=print) -> str:
    """Fajlovi postavljeni na data.gov.rs dobijaju nov URL pri svakoj izmeni – uzmi trenutni."""
    if not src.get("dataset_id") or not src.get("resource_id"):
        return src["url"]
    try:
        ds = get_json(f"https://data.gov.rs/api/1/datasets/{src['dataset_id']}/")
    except HttpError as e:
        # portal je u decembru 2026. šest dana odbijao GitHub (403) i baza se tada nije pravila; većina lanaca drži
        # cenovnik na svom sajtu, na stalnoj adresi, pa za njih portal i nije potreban
        if (urllib.parse.urlsplit(src["url"]).hostname or "").endswith("data.gov.rs"):
            raise
        log(f"  portal ne odgovara, koristi se poznata adresa ({src['org']}): {e}")
        return src["url"]
    for r in ds.get("resources", []):
        if r.get("id") == src["resource_id"]:
            return r["url"]
    # lanac je obrisao stari fajl i postavio nov: uzmi najnoviji cenovnik iz istog dataseta koji još ne koristimo,
    # umesto da lanac ispadne iz baze do sledećeg nedeljnog osvežavanja spiska
    from .discover import check_header, csv_resources
    for r in sorted(csv_resources(ds), key=lambda r: r.get("last_modified") or "", reverse=True):
        if r.get("id") not in known and (head := check_header(r["url"])):
            src["delimiter"] = head[1]
            return r["url"]
    raise LookupError(f"resurs {src['resource_id']} više ne postoji u datasetu {src['dataset_id']}")


def parse_csv(f, chain: Chain, delimiter: str | None = None):
    """Generator Row-ova iz CSV fajla (file-like, tekst)."""
    first = f.readline()
    delim = delimiter or sniff_delimiter(first)
    headers = next(csv.reader([first], delimiter=delim))
    cols = map_columns(headers)
    if not {"ean", "format", "price", "name"} <= cols.keys():
        raise ValueError(f"nepoznat format zaglavlja: {headers}")

    def g(r, k):
        i = cols.get(k)
        return r[i].strip() if i is not None and i < len(r) else ""

    for r in csv.reader(f, delimiter=delim):
        if not r or len(r) < 4:
            continue
        price = parse_price(g(r, "price"))
        name = g(r, "name")
        if price is None or not name:
            continue
        key = product_key(g(r, "ean"), chain.slug)
        ean = re.sub(r"\D", "", g(r, "ean")).lstrip("0")
        if not key:
            # bez barkoda (rinfuz meso, voće, pekara): važi samo unutar lanca, prepoznaje se po nazivu.
            # Dvotačka u oznaci kaže aplikaciji da to nije barkod.
            ean = f"x:{crc32((chain.slug + ' ' + fold(re.sub(r'[^0-9a-zA-ZÀ-ž]+', ' ', name)).strip()).encode()):08x}"
            key = ean
        yield Row(
            key=key, ean=ean, chain=chain.slug,
            format=re.sub(r"\s+", " ", g(r, "format")) or chain.name,
            name=re.sub(r"\s+", " ", name), brand=g(r, "brand"), unit=g(r, "unit"),
            category=g(r, "category"), price=price, unit_price=parse_price(g(r, "unit_price")),
            sale_price=parse_price(g(r, "sale_price")), sale_from=parse_date(g(r, "sale_from")),
            sale_to=parse_date(g(r, "sale_to")), date=parse_date(g(r, "date")),
            snapshot=fold(g(r, "kind")).startswith("mesecn"),
            produce=produce_slug(name, g(r, "category"), g(r, "unit"), price, parse_price(g(r, "unit_price"))),
        )


def latest(rows, into: dict | None = None) -> dict:
    """Zadrži samo najnoviji red po (lanac, format, proizvod).

    Fajl sadrži mesečne preseke + važeći cenovnik; trgovac ne mora ponovo objaviti
    nepromenjene cene, pa je "trenutna" cena red sa najnovijim datumom.
    """
    out = {} if into is None else into
    for r in rows:
        k = (r.chain, r.format, r.key)
        old = out.get(k)
        if old is None or (r.date or "") >= (old.date or ""):
            out[k] = r
    return out


def current(rows) -> dict:
    """Trenutne cene jednog lanca (iz jednog ili više fajlova).

    Važeći cenovnik (VAZECI_CENOVNIK) je kod skoro svih ceo spisak robe koja se danas prodaje, pa što je samo u
    mesečnom preseku više nije u prodaji. Neki (Lilly) u važeći pišu samo izmene: tada važi poslednji presek
    dopunjen njima. Proizvod koji nije ni u poslednjem preseku ni posle njega je povučen.
    """
    last: dict[tuple, dict[bool, str]] = defaultdict(dict)
    rows = list(rows)
    for r in rows:
        d = last[(r.chain, r.format)]
        if (r.date or "") >= d.get(r.snapshot, ""):
            d[r.snapshot] = r.date or ""
    snap, valid = defaultdict(list), defaultdict(list)
    for r in rows:
        f = (r.chain, r.format)
        if (r.date or "") == last[f][r.snapshot]:
            (snap if r.snapshot else valid)[f].append(r)
    out: dict = {}
    for f in last:
        newer = last[f].get(False, "") >= last[f].get(True, "")
        if valid[f] and newer and len(valid[f]) >= 0.5 * len(snap[f]):
            latest(valid[f], out)
        else:
            latest(snap[f] + valid[f], out)
    return out


def clean_sale(r: Row, today: date) -> Row:
    """Izbaci „akciju“ koja to nije: nije niža od redovne cene, ili traje bez kraja otkad se zna
    (jedan lanac drži sniženja od 1.1.2021. bez datuma kraja)."""
    if r.sale_price is None:
        return r
    endless = r.sale_to is None and (r.sale_from or "") < (today - timedelta(days=45)).isoformat()
    if r.sale_price >= r.price or (endless and r.sale_from):
        return replace(r, sale_price=None, sale_from=None, sale_to=None)
    return r


def drop_stale(rows: dict, today: date, days: int = 45) -> tuple[dict, dict[str, str]]:
    """Cenovnik koji trgovac ne osvežava više od [days] dana ne pokazuje današnje cene."""
    newest: dict[tuple, str] = {}
    for r in rows.values():
        f = (r.chain, r.format)
        newest[f] = max(newest.get(f, ""), r.date or "")
    limit = (today - timedelta(days=days)).isoformat()
    old = {f: d for f, d in newest.items() if d < limit}
    return ({k: r for k, r in rows.items() if (r.chain, r.format) not in old},
            {f"{c} / {f}": d for (c, f), d in old.items()})


def collapse_stores(rows: dict, limit: int = 20) -> dict:
    """Lanac koji objavljuje zaseban cenovnik za svaku radnju (BENU, 481 apoteka) dobija jedan, sa najčešćom cenom.

    Najniža cena bi inače bila iz jedne apoteke negde u Srbiji, a kupac je ne bi našao u svojoj.
    """
    formats: dict[str, set] = defaultdict(set)
    for c, f, _ in rows:
        formats[c].add(f)
    many = {c for c, fs in formats.items() if len(fs) > limit}
    out = {k: r for k, r in rows.items() if k[0] not in many}
    groups: dict[tuple, list[Row]] = defaultdict(list)
    for (c, _, key), r in rows.items():
        if c in many:
            groups[(c, key)].append(r)
    for (c, key), rs in groups.items():
        n = Counter((r.price, r.sale_price, r.sale_from, r.sale_to) for r in rs)
        top = max(n, key=lambda v: (n[v], v[1] or v[0]))  # nerešeno: viša cena, da se ne obeća previše
        best = next(r for r in rs if (r.price, r.sale_price, r.sale_from, r.sale_to) == top)
        out[(c, "najčešća cena", key)] = replace(best, format="najčešća cena")
    return out


def merge_produce(rows: dict, month: int) -> dict:
    """Krompir, limun, banane… dobijaju zajednički ključ u svim lancima.

    Kad u istom cenovniku na isti proizvod liči više stavki sa bitno različitom cenom, ne zna se koja je prava
    i sve ostaju zasebne, da se ne prikaže izmišljena najniža cena.
    """
    groups: dict[tuple, list] = defaultdict(list)
    for k, r in rows.items():
        if r.produce and in_season(r.produce, month):
            groups[(r.chain, r.format, r.produce)].append(k)
    out = dict(rows)
    for (chain, fmt, slug), keys in groups.items():
        eff = [rows[k].sale_price or rows[k].price for k in keys]
        if max(eff) > 1.1 * min(eff):
            continue
        best = min(keys, key=lambda k: rows[k].sale_price or rows[k].price)
        for k in keys:
            del out[k]
        out[(chain, fmt, f"v:{slug}")] = replace(rows[best], key=f"v:{slug}", ean=f"v:{slug}")
    return out


def split_mismatched(rows: dict, factor: float = 3.0) -> tuple[dict, int]:
    """Isti barkod, a cena nekoliko puta drugačija: jedan lanac prodaje komad, drugi kutiju (Metro „24kom“),
    ili je barkod pogrešno unet. Takve cene se ne porede – postaju zaseban proizvod tog lanca.

    Sa tri i više lanaca ispada onaj ko odskače od medijane; sa dva se ne zna ko je u pravu, pa se razdvajaju oba.
    """
    prices: dict[str, dict[str, list[float]]] = defaultdict(lambda: defaultdict(list))
    for (c, _, key), r in rows.items():
        if not key.startswith(("x:", f"{c}:")):
            prices[key][c].append(r.price)
    bad: set[tuple[str, str]] = set()
    for key, by in prices.items():
        if len(by) < 2:
            continue
        m = {c: median(v) for c, v in by.items()}
        if len(m) == 2:
            if max(m.values()) > factor * min(m.values()):
                bad.update((c, key) for c in m)
            continue
        mid = median(m.values())
        bad.update((c, key) for c, v in m.items() if v > factor * mid or v < mid / factor)
    out = {}
    for (c, f, key), r in rows.items():
        if (c, key) in bad:
            r = replace(r, key=f"{c}:{key}")
        out[(c, f, r.key)] = r
    return out, len(bad)


class LastGood:
    """Poslednji uspešno preuzet cenovnik svakog izvora. Kad sajt lanca jedan dan ne radi, važe njegove jučerašnje cene,
    umesto da lanac tog dana nestane iz aplikacije."""

    def __init__(self, folder: Path | None, today: date, days: int = 10):
        self.folder, self.today, self.days = folder, today, days

    def _file(self, src: dict) -> Path:
        return self.folder / f"{src.get('resource_id') or format(crc32(src['url'].encode()), '08x')}.json.gz"

    def save(self, src: dict, rows: list[Row]):
        if not self.folder or not rows:
            return
        self.folder.mkdir(parents=True, exist_ok=True)
        names = [f.name for f in fields(Row)]
        with gzip.open(self._file(src), "wt", encoding="utf-8", compresslevel=3) as f:
            json.dump({"day": self.today.isoformat(), "fields": names, "rows": [[getattr(r, n) for n in names] for r in rows]},
                      f, ensure_ascii=False, separators=(",", ":"))

    def load(self, src: dict) -> tuple[list[Row], str]:
        if not self.folder or not self._file(src).exists():
            return [], ""
        with gzip.open(self._file(src), "rt", encoding="utf-8") as f:
            d = json.load(f)
        if (self.today - date.fromisoformat(d["day"])).days > self.days or d["fields"] != [f.name for f in fields(Row)]:
            return [], ""
        return [Row(*r) for r in d["rows"]], d["day"]


def ingest(sources: list[dict], chains: list[Chain], workers: int = 6, log=print, today: date | None = None,
           cache: Path | None = None):
    """Vrati (dict trenutnih Row-ova, lista korišćenih lanaca, izveštaj po izvoru)."""
    today = today or date.today()
    last = LastGood(cache, today)
    known = frozenset(s["resource_id"] for s in sources if s.get("resource_id"))
    used: dict[str, Chain] = {}
    report = []

    def one(src):
        ch = chain_for_org(src["org"], chains)
        try:
            src["url"] = fresh_url(src, known, log)
            f = _stream_lines(src["url"])
            # samo poslednji presek i poslednji važeći; ranije mesece ne treba držati u memoriji
            newest: dict[tuple, str] = {}
            kept: dict[tuple, list[Row]] = defaultdict(list)
            for r in parse_csv(f, ch, src.get("delimiter")):
                k, d = (r.format, r.snapshot), r.date or ""
                if d > newest.get(k, ""):
                    newest[k] = d
                    kept[k] = []
                if d == newest.get(k, ""):
                    kept[k].append(r)
            rows = [r for v in kept.values() for r in v]
            if not rows:
                raise ValueError("cenovnik je prazan")
            last.save(src, rows)
            return src, ch, rows, None, ""
        except Exception as e:  # jedan pokvaren izvor ne sme da obori ceo build – beleži se u izveštaj
            rows, day = _saved(src)
            return src, ch, rows, f"{type(e).__name__}: {e}", day

    def _saved(src):
        try:
            return last.load(src)
        except (OSError, ValueError, TypeError, KeyError) as e:
            log(f"  sačuvan cenovnik se ne čita ({src['org']}): {e}")
            return [], ""

    by_chain: dict[str, list[Row]] = defaultdict(list)
    with ThreadPoolExecutor(workers) as ex:
        for src, ch, part, err, day in ex.map(one, sources):
            report.append({"org": src["org"], "chain": ch.slug, "url": src["url"],
                           "rows": len(part), "error": err, "saved": day or None})
            if err:
                log(f"  GREŠKA {src['org']}: {err}" + (f" -> važi cenovnik preuzet {day}" if day else ""))
                if not part:
                    continue
            used[ch.slug] = ch
            by_chain[ch.slug] += part

    merged: dict = {}
    for slug, part in by_chain.items():
        cur = current(part)
        log(f"  {slug:<26} {len(cur):>7} cena")
        merged.update((k, clean_sale(r, today)) for k, r in cur.items())
    merged, stale = drop_stale(merged, today)
    for f, d in stale.items():
        log(f"  ZASTAREO cenovnik, ne koristi se: {f} (poslednji {d})")
    merged = collapse_stores(merged)
    merged = add_basics(merge_produce(merged, today.month))
    merged, n = split_mismatched(merged)
    log(f"  razdvojeno {n} cena koje pod istim barkodom nisu isti proizvod (komad/kutija, pogrešan barkod)")
    alive = {r.chain for r in merged.values()}
    return merged, [c for s, c in used.items() if s in alive], report


def main(argv=None):
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("--sources", default="data/sources.json")
    ap.add_argument("--chains", default="data/chains.json")
    a = ap.parse_args(argv)
    srcs = json.loads(Path(a.sources).read_text("utf-8"))
    rows, used, _ = ingest(srcs, load_chains(Path(a.chains)), log=lambda m: print(m, file=sys.stderr))
    c = Counter(r.chain for r in rows.values())
    for k, v in c.most_common():
        print(f"{k:<16}{v:>8}")
    print("ukupno", len(rows), "proizvoda:", len({r.key for r in rows.values()}))


if __name__ == "__main__":
    main()
