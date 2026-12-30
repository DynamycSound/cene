# Izgled aplikacije Cene

Čitaj pre svake izmene ekrana. Boje, razmaci i oblici su u `app/lib/ui/theme.dart`, zajednički delovi u `app/lib/ui/widgets.dart`.

## Za koga i za šta
Neko stoji u prodavnici ili pravi spisak kod kuće i pita: gde je ovo najjeftinije? Odgovor (radnja i cena) mora da se vidi bez skrolovanja i bez čitanja.

## Znak aplikacije
Papirna etiketa sa rupicom (`PriceTag`). Koristi se **samo** za najbolju cenu na ekranu, jednom po ekranu. Nigde drugde, ni kao ukras.

## Boje
| | tamna | svetla |
|---|---|---|
| podloga | #121413 | #FAFAF7 |
| polje, pločica (`boje.soft`) | #1D201E | #F0F0EA |
| list, prozor | #262A27 | #FFFFFF |
| tekst | #F1F3EE | #171A18 |
| sporedni tekst (`boje.muted`) | #A7AEA9 | #5C645F |
| linija (`boje.line`) | #2A2E2B | #E3E4DD |
| akcenat | #4CC777 | #17803D |
| etiketa | #F6F1E4 | #14532D |

Zeleno je samo ono što se dodiruje ili je izabrano. Crveno je samo greška. Boja lanca postoji samo u njegovom logotipu.

## Raspored
- Razmaci 4, 8, 16, 32. Ivica ekrana 16.
- Redovi su ravni, sa linijom uvučenom do teksta. Nema kartica u karticama.
- Jedno puno dugme po ekranu. Ostalo su redovi sa zelenim tekstom.
- Najmanja meta za prst je 48.
- Slike proizvoda su uvek na beloj podlozi, i u tamnoj temi. Bez slike: prigušena sličica kategorije.

## Pravila iz Stefanovih primedbi
- Iznos koji ne pokriva ceo spisak se ne prikazuje kao cena spiska. „Maxi 449,95, nema hleb“ zbunjuje; umesto toga plan: šta kupiti u kojoj radnji i koliko ukupno.
- Cena uz radnju mora da važi baš u toj radnji. Cena sa sajta lanca ili iz radnje u drugom gradu nije najniža cena.
- Popularno ide prvo (običan hleb, mleko 2,8%), a omiljeno pre svega ostalog.
- Srce = omiljeno, svuda isto. U redu je malo i zeleno, dugme je samo na ekranu proizvoda; dug pritisak na red radi isto.

## Tekst
- Kratko, na „ti“, bez roda gde može („Gde kupuješ?“).
- Cena ima tvrdi razmak pre „din“, količina pre jedinice (`fmtPrice`, `keepUnits`).
- Bez tačke u sredini reda kao razdelnika, bez crtica kao rečeničnog znaka.
- Greška kaže šta se desilo i šta da uradiš. Tehnički razlog je samo u Opcije, Napredno.
- Ne pita se „Da li si siguran?“. Uradi se odmah i ponudi „Vrati“.

## Provera pre kraja
Tamna i svetla tema, veličina slova 1.0 i 1.3, bez interneta, bez dozvole za lokaciju, prazan spisak, dug naziv proizvoda.
