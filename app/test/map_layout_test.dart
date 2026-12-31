import 'dart:io';

import 'package:cene/data/db.dart';
import 'package:cene/data/models.dart';
import 'package:cene/ui/map_layout.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

MapShop chain(int id, double lat, double lon) => MapShop.chain(Place(id, 1, null, LatLng(lat, lon)));
MapShop other(String kind, double lat, double lon) => MapShop.other(OtherStore(kind, 'x', '', '', lat, lon));

void main() {
  test('apoteka pored Proletera se vidi čim je mapa na nivou ulice', () {
    // MedicPharm i Proleter u Bulevaru, oko 40 m jedno od drugog
    final shops = [chain(97, 43.90232, 20.36908), other('apoteka', 43.90222, 20.36860)];
    for (final z in [15.0, 16.0, 17.0]) {
      final m = layoutMarks(shops, z);
      expect(m.map((x) => x.kind), everyElement(isNot(MarkKind.dot)), reason: 'uvećanje $z');
    }
  });

  test('izdaleka se vide samo lanci', () {
    final shops = [chain(1, 43.90, 20.35), other('apoteka', 43.80, 20.60)];
    expect(layoutMarks(shops, 11).map((m) => m.shop.place?.id), [1]);
    expect(layoutMarks(shops, 13).map((m) => m.kind), [MarkKind.dot, MarkKind.pin]);
  });

  test('izdaleka su radnje spojene u krugove sa brojem, a nijedna se ne izgubi', () {
    final shops = [for (var i = 0; i < 4000; i++) chain(i, 42.5 + (i * 7 % 353) * 0.01, 19.2 + (i * 11 % 367) * 0.01)];
    for (final z in [6.0, 7.5, 9.0, 11.5]) {
      final m = layoutMarks(shops, z);
      expect(m.fold(0, (n, x) => n + x.count), 4000, reason: 'uvećanje $z');
      expect(m.where((x) => x.kind == MarkKind.dot), isEmpty);
      if (z < 8) expect(m.length, lessThan(120));
    }
    // dve radnje na granici kvadrata su jedan krug, a ne dva jedan preko drugog
    final pair = layoutMarks([for (var i = 0; i < 40; i++) chain(i, 43.9, 20.0 + i * 0.002)], 7);
    expect(pair.map((x) => x.count), [40]);
  });

  test('oznake se ne preklapaju, a nijedna radnja ne nestane', () {
    final shops = [for (var i = 0; i < 400; i++) chain(i, 44.80 + (i % 20) * 0.0004, 20.46 + (i ~/ 20) * 0.0004)];
    final m = layoutMarks(shops, 15);
    expect(m, hasLength(400));
    final pins = m.where((x) => x.kind != MarkKind.dot).length;
    expect(pins, inInclusiveRange(10, 200));
    // poslednja se crta najvažnija (prva u spisku), preko ostalih
    expect(m.last.shop.place!.id, 0);
  });

  test('mreža daje samo radnje u okviru, istim redosledom', () {
    final shops = [for (var i = 0; i < 300; i++) chain(i, 43.0 + (i * 7 % 300) * 0.01, 20.0 + (i * 11 % 300) * 0.01)];
    final grid = ShopGrid(shops);
    for (final d in [0.05, 0.4, 5.0]) {
      final b = LatLngBounds(LatLng(44 - d, 21 - d), LatLng(44 + d, 21 + d));
      expect(grid.within(b), shops.where((s) => b.contains(s.at)).toList(), reason: '$d');
    }
  });

  test('baza bez tabele radnji bez cenovnika (starija objavljena) daje prazan spisak', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('cene');
    final path = '${dir.path}/db.sqlite';
    final raw = await databaseFactoryFfi.openDatabase(path);
    expect(await PriceDb.readOthers(raw, const LatLng(43, 20), const LatLng(44, 21)), isEmpty);
    await raw.execute('CREATE TABLE other_stores(id INTEGER PRIMARY KEY, kind TEXT, name TEXT, address TEXT, city TEXT, lat REAL, lon REAL)');
    await raw.insert('other_stores', {'kind': 'apoteka', 'name': 'Апотека Ива', 'address': null, 'city': 'Чачак', 'lat': 43.9, 'lon': 20.3});
    final o = (await PriceDb.readOthers(raw, const LatLng(43, 20), const LatLng(44, 21))).single;
    expect((o.kind, o.name, o.address, o.city), ('apoteka', 'Apoteka Iva', '', 'Čačak'));
    await raw.close();
    await dir.delete(recursive: true);
  });
}
