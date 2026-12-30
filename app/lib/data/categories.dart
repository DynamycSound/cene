import '../util/fold.dart';

/// Grupa na početnom ekranu: slika (`assets/kategorije/<slika>.webp`), naziv i kategorije iz Pravilnika.
class CategoryGroup {
  final String image, name;
  /// kratak naziv za filter -> zvanična kategorija
  final Map<String, String> parts;
  /// filter sa kojim se grupa otvara (null = sve)
  final String? start;
  const CategoryGroup(this.image, this.name, this.parts, {this.start});
  Iterable<String> get categories => parts.values;
}

const categoryGroups = [
  CategoryGroup('mleko', 'Mlečno i jaja', {'Mlečno i jaja': 'Mleko, mlečni i mešoviti proizvodi, jaja'}),
  CategoryGroup('voce', 'Voće i povrće', {'Sveže': 'Sveže voće i povrće', 'Prerađeno': 'Prerada voća i povrća i biljni namazi'}, start: 'Sveže'),
  CategoryGroup('hleb', 'Hleb i peciva', {'Hleb i peciva': 'Hleb i peciva'}),
  CategoryGroup('meso', 'Meso i riba', {'Meso': 'Sveže i prerađeno meso', 'Riba': 'Sveža i prerađena riba'}),
  CategoryGroup('pice', 'Piće i kafa', {'Bezalkoholno i kafa': 'Bezalkoholna pića, kafa, čaj', 'Alkohol': 'Alkoholna pića'}),
  CategoryGroup('slatkisi', 'Slatko i slano', {'Slatko': 'Slatki konditori i cerealije', 'Slano': 'Slani konditori'}),
  CategoryGroup('ostava', 'Osnovno', {
    'Brašno': 'Brašno, dodaci za pečenje i kolače i praškasti deserti',
    'Testenine': 'Testenine i kore',
    'Ulje i mast': 'Ulja i masti',
    'Šećer i med': 'Šećer i med',
    'Pirinač': 'Pirinač i druge žitarice',
    'Supe i začini': 'Supe, so, začini i prilozi jelima',
    'Smrznuto': 'Smrznuti proizvodi',
  }),
  CategoryGroup('hemija', 'Za kuću', {'Hemija': 'Kućna hemija', 'Papir i kuhinja': 'Papirna i kuhinjska galanterija'}),
  CategoryGroup('kozmetika', 'Higijena', {'Kozmetika': 'Lična higijena i kozmetika', 'Pelene': 'Pelene', 'Hrana za bebe': 'Hrana za bebe'}),
];

final _byPrefix = {for (final g in categoryGroups) for (final c in g.categories) _prefix(c): c};

String _prefix(String s) {
  final f = fold(s).replaceAll(RegExp(r'\s+'), ' ').trim();
  return f.length > 18 ? f.substring(0, 18) : f;
}

/// Lanci iste kategorije pišu velikim slovima, bez kvačica ili skraćeno. Null = nije jedna od naših.
String? officialCategory(String raw) => _byPrefix[_prefix(raw)];
