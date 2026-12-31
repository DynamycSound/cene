import 'dart:ui';

import 'package:flutter_map/flutter_map.dart' show Epsg3857, LatLngBounds;
import 'package:latlong2/latlong.dart';

import '../data/models.dart';

/// Jedna radnja na mapi: iz lanca sa cenovnikom ([place]) ili bez njega ([other]).
class MapShop {
  final Place? place;
  final OtherStore? other;
  final Offer? offer; // cena traženog proizvoda u toj radnji
  final bool mine; // lanac izabran u „Radnje“
  final LatLng at;
  MapShop.chain(Place p, {this.offer, this.mine = false})
      : place = p,
        other = null,
        at = p.at;
  MapShop.other(OtherStore o)
      : place = null,
        other = o,
        offer = null,
        mine = false,
        at = LatLng(o.lat, o.lon);
}

enum MarkKind { dot, pin, labeled, cluster }

class MapMark {
  final MapShop shop;
  final MarkKind kind;
  final Offset shift; // pomeraj oznake kad su dve radnje jedna uz drugu
  final int count; // koliko radnji je u krugu
  final LatLng? center; // sredina kruga
  const MapMark(this.shop, this.kind, [this.shift = Offset.zero])
      : count = 1,
        center = null;
  const MapMark.cluster(this.shop, this.count, this.center)
      : kind = MarkKind.cluster,
        shift = Offset.zero;
}

/// Radnje po kvadratima od oko 2 km, da se pri pomeranju mape ne prolazi kroz sve.
class ShopGrid {
  static const _n = 50; // kvadrat = 1/50 stepena
  final List<MapShop> shops;
  final _cells = <(int, int), List<int>>{};

  ShopGrid(this.shops) {
    for (final (i, s) in shops.indexed) {
      (_cells[((s.at.latitude * _n).floor(), (s.at.longitude * _n).floor())] ??= []).add(i);
    }
  }

  /// radnje u okviru, istim redosledom (od najvažnije)
  List<MapShop> within(LatLngBounds b) {
    final ids = <int>[];
    final (y0, y1) = ((b.south * _n).floor(), (b.north * _n).floor());
    final (x0, x1) = ((b.west * _n).floor(), (b.east * _n).floor());
    if ((y1 - y0 + 1) * (x1 - x0 + 1) >= _cells.length) {
      ids.addAll([for (final (i, s) in shops.indexed) if (b.contains(s.at)) i]);
    } else {
      for (var y = y0; y <= y1; y++) {
        for (var x = x0; x <= x1; x++) {
          for (final i in _cells[(y, x)] ?? const <int>[]) {
            if (b.contains(shops[i].at)) ids.add(i);
          }
        }
      }
      ids.sort();
    }
    return [for (final i in ids) shops[i]];
  }
}

/// ispod ovog uvećanja radnje su spojene u krugove; radnje bez cenovnika se čitaju i vide tek od [othersFrom]
const clusterBelow = 12.0, othersFrom = 13.0;

LatLng _center(List<MapShop> c) => LatLng(
    c.fold(0.0, (n, s) => n + s.at.latitude) / c.length, c.fold(0.0, (n, s) => n + s.at.longitude) / c.length);

List<MapMark> _clusters(List<MapShop> shops, double zoom) {
  const crs = Epsg3857();
  const cell = 76.0;
  final cells = <(int, int), List<MapShop>>{};
  for (final s in shops) {
    if (s.other != null) continue;
    final p = crs.latLngToOffset(s.at, zoom);
    (cells[((p.dx / cell).floor(), (p.dy / cell).floor())] ??= []).add(s);
  }
  // grad na granici dva kvadrata bi dobio dva kruga jedan preko drugog: manji se pripoji većem
  final groups = <(Offset, List<MapShop>)>[];
  for (final c in cells.values.toList()..sort((a, b) => b.length.compareTo(a.length))) {
    final at = crs.latLngToOffset(_center(c), zoom);
    final near = groups.where((g) => (g.$1 - at).distance < 52).firstOrNull;
    near == null ? groups.add((at, c)) : near.$2.addAll(c);
  }
  return [
    for (final (_, c) in groups) c.length == 1 ? MapMark(c.first, MarkKind.pin) : MapMark.cluster(c.first, c.length, _center(c)),
  ];
}

/// Raspored oznaka za jedan nivo uvećanja: važnije radnje dobijaju oznaku prve, a one koje bi se preklopile
/// pomere se u stranu ili postanu tačka. Tako se vide i Proleter i apoteka pored njega, a grad nije gomila logotipa.
///
/// Izdaleka se radnje jednog kraja spoje u krug sa brojem, da se ne crta hiljade tačaka jedna preko druge.
///
/// [shops] su poređane od najvažnije.
List<MapMark> layoutMarks(List<MapShop> shops, double zoom) {
  if (zoom < clusterBelow && shops.every((s) => s.offer == null)) return _clusters(shops, zoom);
  const crs = Epsg3857();
  const cell = 120.0;
  final taken = <(int, int), List<Rect>>{};

  bool fits(Rect r) {
    for (var x = (r.left / cell).floor() - 1; x <= (r.right / cell).floor() + 1; x++) {
      for (var y = (r.top / cell).floor() - 1; y <= (r.bottom / cell).floor() + 1; y++) {
        for (final t in taken[(x, y)] ?? const <Rect>[]) {
          if (t.overlaps(r)) return false;
        }
      }
    }
    return true;
  }

  void take(Rect r) => (taken[((r.center.dx / cell).floor(), (r.center.dy / cell).floor())] ??= []).add(r);

  final dots = <MapMark>[], pins = <MapMark>[];
  for (final s in shops) {
    final other = s.other != null;
    if (other && zoom < othersFrom) continue;
    if (zoom < (other ? 14 : 11)) {
      dots.add(MapMark(s, MarkKind.dot));
      continue;
    }
    final p = crs.latLngToOffset(s.at, zoom);
    final size = s.offer != null ? const Size(88, 34) : Size.square(other ? 28 : 34);
    // naziv ispod oznake tek kad se vidi ulica
    if (other && zoom >= 16) {
      final r = Rect.fromCenter(center: p, width: 92, height: 28).expandToInclude(Rect.fromLTWH(p.dx - 46, p.dy, 92, 32));
      if (fits(r)) {
        take(r);
        pins.add(MapMark(s, MarkKind.labeled));
        continue;
      }
    }
    final step = size.width / 2 + 16;
    var placed = false;
    for (final shift in [
      Offset.zero,
      if (zoom >= 15) ...[Offset(step, 0), Offset(-step, 0), const Offset(0, 32), const Offset(0, -32)],
    ]) {
      final r = Rect.fromCenter(center: p + shift, width: size.width, height: size.height);
      if (!fits(r)) continue;
      take(r);
      pins.add(MapMark(s, MarkKind.pin, shift));
      placed = true;
      break;
    }
    if (!placed) dots.add(MapMark(s, MarkKind.dot));
  }
  // tačke ispod oznaka; važnije oznake poslednje, preko ostalih
  return [...dots.reversed, ...pins.reversed];
}
