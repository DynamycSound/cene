import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

int todayInt([DateTime? d]) {
  d ??= DateTime.now();
  return d.year * 10000 + d.month * 100 + d.day;
}

String fmtDateInt(int? d) {
  if (d == null) return '';
  final y = d ~/ 10000, m = (d ~/ 100) % 100, day = d % 100;
  return '$day.$m.$y.';
}

String fmtPrice(double? p) {
  if (p == null) return '–';
  final whole = p.truncate();
  final dec = ((p - whole) * 100).round();
  final s = whole.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => '.');
  // tvrdi razmak: iznos i „din“ se nikad ne lome u dva reda
  return dec == 0 ? '$s\u00A0din' : '$s,${dec.toString().padLeft(2, '0')}\u00A0din';
}

/// „2,8% 1 l“: broj i jedinica se ne razdvajaju u dva reda
String keepUnits(String name) =>
    name.replaceAllMapped(RegExp(r'(\d) (g|kg|l|dl|cl|ml|kom|m|cm|w)(?![a-zčćžšđ])', caseSensitive: false), (m) => '${m[1]}\u00A0${m[2]}');

final _amount = RegExp(r'(?<![\d,.x])(?:(\d+)\s?x\s?)?(\d+(?:[.,]\d+)?)\s?(kg|g|l|dl|cl|ml)(?![a-zčćžšđ])', caseSensitive: false);

/// Količina iz naziva („2x200 g“ = 0,4 kg, „1,5 l“ = 1,5 l). Null kad je nema ili kad ih je više različitih.
///
/// Cenu po kilogramu/litru računamo sami: lanci to polje popunjavaju različito (po kg, po komadu, po pakovanju).
({double qty, String unit})? packSize(String name) {
  ({double qty, String unit})? out;
  for (final m in _amount.allMatches(name)) {
    final n = double.tryParse(m.group(2)!.replaceAll(',', '.')) ?? 0;
    final (unit, f) = switch (m.group(3)!.toLowerCase()) {
      'kg' => ('kg', 1.0),
      'g' => ('kg', 0.001),
      'l' => ('l', 1.0),
      'dl' => ('l', 0.1),
      'cl' => ('l', 0.01),
      _ => ('l', 0.001),
    };
    final q = n * f * (int.tryParse(m.group(1) ?? '') ?? 1);
    if (q < 0.005 || q > 60) continue;
    if (out != null && (out.unit != unit || (out.qty - q).abs() > 1e-6)) return null;
    out = (qty: q, unit: unit);
  }
  return out;
}

/// „259,96 din/kg“; null kad količina nije poznata ili je već tačno 1 kg / 1 l
String? perUnit(String name, double price) {
  final s = packSize(name);
  if (s == null || (s.qty - 1).abs() < 1e-6) return null;
  final v = price / s.qty;
  // iznad 100 din pare ne znače ništa
  return '${fmtPrice(v >= 100 ? v.roundToDouble() : v)}/${s.unit}';
}

Color parseColor(String? hex) {
  final h = (hex ?? '#607D8B').replaceFirst('#', '');
  return Color(int.parse('FF$h', radix: 16));
}

class Chain {
  final int id;
  final String slug, name, kind;
  final Color color;
  final String? url, searchUrl;
  Chain(this.id, this.slug, this.name, this.kind, this.color, this.url, this.searchUrl);

  /// gov = cene iz zvaničnih cenovnika u bazi; web = pretraga sajta uživo; link = samo link ka sajtu
  bool get isGov => kind == 'gov';
}

class Format {
  final int id, chainId;
  final String name;
  Format(this.id, this.chainId, this.name);
}

class ProductHit {
  final int id, nChains;
  final String ean, name, brand, unit;
  /// mala slika za listu i velika za ekran proizvoda
  final String? image, imageBig;
  /// najniža cena među izabranim radnjama (null = nema ga ni u jednoj izabranoj)
  final double? bestSelected;
  final double bestAll;
  /// sličica kategorije za proizvod bez fotografije
  final String? group;
  /// broj izabranih lanaca koji imaju proizvod
  final int offers;
  /// najpovoljnija ponuda među izabranim radnjama (popunjava [PriceDb.withBest])
  Offer? best;
  /// pravi barkod; interne oznake („v:banana“, „x:…“) se ne prikazuju
  bool get hasBarcode => !ean.contains(':') && ean.length >= 8;
  ProductHit({required this.id, required this.ean, required this.name, required this.brand,
      required this.unit, this.image, this.imageBig, this.group, required this.nChains, this.bestSelected,
      required this.bestAll, required this.offers});
}

class Offer {
  final int productId, formatId;
  final Chain chain;
  /// cenovnik unutar lanca („Mega Maxi“), null kad lanac ima samo jedan
  final String? formatName;
  final double price;
  final double? unitPrice, salePrice;
  final int? saleFrom, saleTo, date;
  Offer({required this.productId, required this.formatId, required this.chain,
      this.formatName, required this.price, this.unitPrice, this.salePrice,
      this.saleFrom, this.saleTo, this.date});

  String get label => chain.name;

  bool get onSale {
    final t = todayInt();
    return salePrice != null && salePrice! < price && (saleFrom == null || saleFrom! <= t) && (saleTo == null || saleTo! >= t);
  }

  double get effective => onSale ? salePrice! : price;
}

/// Ponude jednog lanca za proizvod. Maxi, Mega Maxi, Shop&Go… su za kupca jedan lanac;
/// cenovnici (formati) se pominju samo kad im se cene razlikuju.
class ChainOffer {
  final List<Offer> offers; // od najjeftinije
  ChainOffer(this.offers);

  Chain get chain => offers.first.chain;
  Offer get best => offers.first;
  bool get varies => offers.last.effective - offers.first.effective >= 0.01;

  /// „U radnjama Shop and Go. Drugde do 209,99 din“ kad cena zavisi od vrste radnje
  String? get formatNote {
    if (!varies) return null;
    final at = {
      for (final o in offers)
        if (o.effective - best.effective < 0.01 && o.formatName != null) o.formatName!,
    };
    final max = fmtPrice(offers.last.effective);
    return at.isEmpty || at.length > 3 ? 'U nekim radnjama do $max' : 'Samo ${at.join(', ')}, drugde do $max';
  }
}

/// po jedan red za lanac, od najjeftinijeg
List<ChainOffer> groupByChain(Iterable<Offer> offers) {
  final m = <int, List<Offer>>{};
  for (final o in offers) {
    m.putIfAbsent(o.chain.id, () => []).add(o);
  }
  return [for (final l in m.values) ChainOffer(l..sort((a, b) => a.effective.compareTo(b.effective)))]
    ..sort((a, b) => a.best.effective.compareTo(b.best.effective));
}

class Store {
  final int id, chainId;
  final int? formatId;
  final String name, address, city;
  final double lat, lon;
  Store(this.id, this.chainId, this.formatId, this.name, this.address, this.city, this.lat, this.lon);
}

/// Mesto radnje lanca. Sva stoje u memoriji (oko 4.300), a naziv i adresa se čitaju tek kad korisnik dodirne radnju.
class Place {
  final int id, chainId;
  final int? formatId;
  final LatLng at;
  const Place(this.id, this.chainId, this.formatId, this.at);
}

/// Radnja koja ne objavljuje cenovnik (apoteka, diskont pića, pekara…): na mapi se vidi, ali bez cena.
class OtherStore {
  final String kind; // ključ iz [storeKinds]
  final String name, address, city;
  final double lat, lon;
  OtherStore(this.kind, this.name, this.address, this.city, this.lat, this.lon);
}

/// vrsta radnje -> naziv, i kad u podacima nema imena
const storeKinds = {
  'apoteka': 'Apoteka',
  'market': 'Prodavnica',
  'pice': 'Diskont pića',
  'pekara': 'Pekara',
  'mesara': 'Mesara',
  'voce': 'Voće i hrana',
  'drogerija': 'Drogerija',
  'tehnika': 'Tehnika',
  'kuca': 'Za kuću',
  'brza_hrana': 'Brza hrana',
  'kiosk': 'Kiosk',
};

/// „1 lanac“, „3 lanca“, „5 lanaca“, „21 lanac“ – srpska množina
String plural(int n, String one, String few, String many) {
  final d10 = n % 10, d100 = n % 100;
  if (d10 == 1 && d100 != 11) return '$n $one';
  if (d10 >= 2 && d10 <= 4 && (d100 < 12 || d100 > 14)) return '$n $few';
  return '$n $many';
}
