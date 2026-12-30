import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Stavka spiska se pamti po EAN-u i nazivu (id proizvoda se menja sa svakom bazom).
class ListItem {
  final String ean;
  String name; // prikazni naziv; osvežava se iz nove baze (čišći nazivi)
  int qty;
  bool done; // već u korpi
  ListItem(this.ean, this.name, [this.qty = 1, this.done = false]);
  Map<String, dynamic> toJson() => {'ean': ean, 'name': name, 'qty': qty, if (done) 'done': true};
  factory ListItem.fromJson(Map<String, dynamic> j) =>
      ListItem(j['ean'] as String, j['name'] as String, (j['qty'] ?? 1) as int, (j['done'] ?? false) as bool);
}

class ShoppingList extends ChangeNotifier {
  late SharedPreferences _p;
  final List<ListItem> items = [];

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    final raw = _p.getString('list');
    if (raw != null) {
      items.addAll((jsonDecode(raw) as List).map((e) => ListItem.fromJson(e as Map<String, dynamic>)));
    }
  }

  Future<void> _save() async {
    await _p.setString('list', jsonEncode(items.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  bool contains(String ean) => items.any((i) => i.ean == ean);

  Future<void> add(String ean, String name) async {
    final ex = items.where((i) => i.ean == ean);
    if (ex.isNotEmpty) {
      ex.first.qty++;
    } else {
      items.add(ListItem(ean, name));
    }
    await _save();
  }

  /// nazivi iz trenutne baze; čuva se samo ako se nešto promenilo
  Future<void> rename(Map<ListItem, String> names) async {
    var changed = false;
    for (final e in names.entries) {
      if (items.contains(e.key) && e.key.name != e.value) {
        e.key.name = e.value;
        changed = true;
      }
    }
    if (changed) await _save();
  }

  Future<void> setQty(ListItem it, int qty) async {
    if (qty <= 0) {
      items.remove(it);
    } else {
      it.qty = qty;
    }
    await _save();
  }

  int qtyOf(String ean) => items.where((i) => i.ean == ean).fold(0, (s, i) => s + i.qty);

  Future<void> setDone(ListItem it, bool v) async {
    it.done = v;
    await _save();
  }

  /// vraća izbačenu stavku na isto mesto („Vrati“)
  Future<void> restore(ListItem it, int at) async {
    items.insert(at.clamp(0, items.length), it);
    await _save();
  }

  Future<void> restoreAll(List<ListItem> old) async {
    items
      ..clear()
      ..addAll(old);
    await _save();
  }

  Future<void> clear() async {
    items.clear();
    await _save();
  }
}

/// Šta se kupuje u jednoj radnji.
class TripStop {
  final List<(ListItem, Offer)> lines;
  TripStop(this.lines);

  Chain get chain => lines.first.$2.chain;
  int get formatId => lines.first.$2.formatId;
  /// cenovnik lanca po kome je računato („Mega Maxi“), null kad lanac ima samo jedan
  String? get formatName => lines.first.$2.formatName;
  double get total => lines.fold(0, (s, l) => s + l.$2.effective * l.$1.qty);
}

/// Cela kupovina: gde se šta kupuje i koliko to ukupno košta.
class Trip {
  final List<TripStop> stops;
  Trip(this.stops);

  double get total => stops.fold(0, (s, x) => s + x.total);
  int get count => stops.fold(0, (s, x) => s + x.lines.length);
}

class TripPlan {
  /// Najjeftinija kupovina u jednoj, dve i tri radnje. Svaka ima isti broj stavki, pa se iznosi smeju porediti,
  /// a više radnji se nudi samo kad je zaista jeftinije.
  final List<Trip> trips;
  /// radnje koje same imaju ceo spisak, od najjeftinije; po jedna za lanac
  final List<Trip> single;
  /// stavke kojih nema ni u jednoj od ponuđenih kupovina
  final List<ListItem> missing;
  TripPlan(this.trips, this.single, this.missing);

  /// Još jedna radnja se predlaže tek kad uštedi bar toliko.
  static const worthIt = 30.0;

  /// [stops] = koliko radnji korisnik hoće da obiđe; 0 = najjeftinije, ali bez odlaska u još jednu radnju zbog sitnine
  Trip? pick(int stops) {
    if (trips.isEmpty) return null;
    if (stops > 0) return trips.lastWhere((t) => t.stops.length <= stops, orElse: () => trips.first);
    var best = trips.first;
    for (final t in trips.skip(1)) {
      if (best.total - t.total >= worthIt * (t.stops.length - best.stops.length)) best = t;
    }
    return best;
  }
}

/// [offers] su ponude po stavci, već filtrirane na izabrane radnje. Jedna fizička radnja ima jedan cenovnik, pa se bira
/// među cenovnicima, a isti lanac se ne obilazi dvaput. Pri istoj ceni prednost ima bliža radnja ([km] po cenovniku).
TripPlan planTrips(List<ListItem> items, Map<ListItem, List<Offer>> offers,
    {int maxStops = 3, double Function(Offer)? km}) {
  final wanted = [for (final it in items) if ((offers[it] ?? const []).isNotEmpty) it];
  final byFormat = <int, List<Offer?>>{};
  for (final (i, it) in wanted.indexed) {
    for (final o in offers[it]!) {
      final row = byFormat.putIfAbsent(o.formatId, () => List.filled(wanted.length, null));
      final old = row[i];
      if (old == null || o.effective < old.effective) row[i] = o;
    }
  }
  final rows = byFormat.values.toList();
  final chain = [for (final r in rows) r.firstWhere((o) => o != null)!.chain.id];
  final dist = [for (final r in rows) km?.call(r.firstWhere((o) => o != null)!) ?? 0.0];

  ({List<int> at, int have, double total, double km}) value(List<int> at) {
    var have = 0, total = 0.0;
    for (final (i, it) in wanted.indexed) {
      double? best;
      for (final f in at) {
        final o = rows[f][i];
        if (o != null && (best == null || o.effective < best)) best = o.effective;
      }
      if (best == null) continue;
      have++;
      total += best * it.qty;
    }
    return (at: at, have: have, total: total, km: at.fold(0, (s, f) => s + dist[f]));
  }

  int order(({List<int> at, int have, double total, double km}) a, ({List<int> at, int have, double total, double km}) b) {
    if (a.have != b.have) return b.have.compareTo(a.have);
    if ((a.total - b.total).abs() >= 0.01) return a.total.compareTo(b.total);
    return a.km.compareTo(b.km);
  }

  Trip build(List<int> at) {
    final lines = {for (final f in at) f: <(ListItem, Offer)>[]};
    for (final (i, it) in wanted.indexed) {
      int? best;
      for (final f in at) {
        final o = rows[f][i];
        if (o != null && (best == null || o.effective < rows[best][i]!.effective - 0.001)) best = f;
      }
      if (best != null) lines[best]!.add((it, rows[best][i]!));
    }
    final stops = [for (final e in lines.entries) if (e.value.isNotEmpty) (e.key, TripStop(e.value))]
      ..sort((a, b) => dist[a.$1].compareTo(dist[b.$1]));
    return Trip([for (final (_, s) in stops) s]);
  }

  final best = <({List<int> at, int have, double total, double km})>[]; // po jedna za 1, 2, 3 radnje
  void walk(List<int> at, int from) {
    if (at.isNotEmpty) {
      final v = value(List.of(at));
      final k = at.length - 1;
      if (best.length <= k) {
        best.add(v);
      } else if (order(v, best[k]) < 0) {
        best[k] = v;
      }
    }
    if (at.length == maxStops) return;
    for (var f = from; f < rows.length; f++) {
      if (at.any((x) => chain[x] == chain[f])) continue;
      walk([...at, f], f + 1);
    }
  }

  walk(const [], 0);
  final most = best.fold(0, (m, v) => v.have > m ? v.have : m);
  final trips = <Trip>[];
  for (final v in best) {
    if (v.have < most) continue; // „jeftinije, ali bez hleba“ nije jeftinije
    // kad ni tri radnje nemaju sve, različite kupovine mogu imati različite stavke, pa se iznosi ne porede
    if (trips.isEmpty || (most == wanted.length && trips.last.total - v.total >= 1)) trips.add(build(v.at));
  }

  final single = <int, ({List<int> at, int have, double total, double km})>{};
  for (var f = 0; f < rows.length; f++) {
    final v = value([f]);
    if (v.have < wanted.length) continue;
    final old = single[chain[f]];
    if (old == null || order(v, old) < 0) single[chain[f]] = v;
  }
  final got = {for (final t in trips.take(1)) for (final s in t.stops) for (final l in s.lines) l.$1};
  return TripPlan(trips, [for (final v in single.values.toList()..sort(order)) build(v.at)],
      [for (final it in items) if (!got.contains(it)) it]);
}
