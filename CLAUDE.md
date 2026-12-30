# Cene

Android aplikacija (Flutter, `app/`) koja poredi cene po radnjama u Srbiji, i Python pipeline (`pipeline/`) koji od zvaničnih cenovnika sa data.gov.rs pravi bazu. GitHub Actions (`prices.yml`) je svaki dan objavljuje u Release „db“, odakle je aplikacija sama preuzima.

- **Izgled:** pre izmene ekrana pročitaj `docs/DESIGN.md`.
- **Šema baze** je 2 (`supportedSchema`). Ako je menjaš, starija aplikacija na telefonu odbija novu bazu.

## Komande
```powershell
# pipeline (iz pipeline\)
python -m pytest -q
python -m cene.stores_osm; python -m cene.stores_official; python -m cene.stores_overture   # radnje, ovim redom
python -m cene.build_db                 # pravi dist\cene.sqlite(.gz) i manifest.json, oko 9 min

# aplikacija (iz app\); podrazumevana Java 11 ne radi
$env:JAVA_HOME='C:\Program Files\Eclipse Adoptium\jdk-17.0.20.101-hotspot'
flutter analyze
flutter test                            # testovi nad pravom bazom traže pipeline\dist\cene.sqlite
flutter build apk --release --split-per-abi --target-platform android-arm64
```

## Zamke
- Cenovnici imaju mesečni presek i važeći cenovnik; koristi se samo važeći (`ingest_gov.current`). Presek sadrži i povučene proizvode.
- Isti barkod nije uvek isti proizvod (komad i kutija): `split_mismatched` ih razdvaja. Voće i povrće nema barkod, spaja se preko `v:<naziv>` (`produce.py`).
- `db_url` sa localhost adresom ostaje na telefonu posle testiranja preko kabla. `AppSettings.load` ga briše.
- Nova baza menja id-eve, pa se zamenjuje samo kad nije otvoren nijedan ekran preko kartica (`DbStore.installPending`).
- Radnje bez cenovnika (apoteke, diskonti pića, pekare) idu u tabelu `other_stores`, ne u `stores`: starije verzije aplikacije padaju na redu bez `chain_id`.
- Mesto radnje se određuje po adresi (`geocode.py`, keš `data/geocode.json`), ne po mapi sa sajta lanca: ta promašuje i 3 km. Radnja koje nema ni na jednom spisku dodaje se u `data/stores_extra.json`.
- OSM ne zna za pola radnji lanaca. Zato za lanac koji objavljuje spisak radnji važi njegov spisak (`chain_lists.py`, poslednji preuzet u `data/stores_official.json`), a tačka iz OSM-a samo kad je to ista radnja. Novi lanac: dodaj čitač i adresu u `LISTS`. Gomex je prepisan u `data/gomex_radnje.txt`, jer ga sajt ne daje bez pregledača.
- Gigatron i Tehnomanija su iza Cloudflare zaštite. Ne zaobilazi se: otvara se njihov sajt.
