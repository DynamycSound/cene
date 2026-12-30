import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class LocationResult {
  final LatLng? pos;
  final String? problem; // zašto lokacija nije dostupna (prikazuje se korisniku)
  /// otvara podešavanja telefona u kojima korisnik to može da ispravi
  final Future<bool> Function()? fix;
  LocationResult(this.pos, [this.problem, this.fix]);
}

class Locator {
  static LatLng? _last;
  static LatLng? get last => _last;

  /// Pamti se samo na telefonu: kad je lokacija isključena, i dalje važe radnje u tvom gradu, a ne iz cele Srbije.
  static void _remember(double lat, double lon) {
    _last = LatLng(lat, lon);
    SharedPreferences.getInstance().then((p) => p.setString('place', '${lat.toStringAsFixed(3)},${lon.toStringAsFixed(3)}'));
  }

  /// [ask] = sme da iskoči pitanje za dozvolu. Pri povratku u aplikaciju ne sme: „Ne“ bi odmah ponovo pitalo, u krug.
  /// [fresh] = korisnik je pritisnuo „Moja lokacija“, pa stara lokacija nije dovoljna.
  static Future<LocationResult> current({bool ask = true, bool fresh = false}) async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      return LocationResult(
          last,
          last == null ? 'Lokacija (GPS) je isključena na telefonu.' : 'Lokacija je isključena, pa važi tvoje poslednje poznato mesto.',
          Geolocator.openLocationSettings);
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied && ask) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.deniedForever) {
      return LocationResult(last, 'Aplikacija nema dozvolu za lokaciju.', Geolocator.openAppSettings);
    }
    if (perm == LocationPermission.denied) return LocationResult(last, 'Aplikacija nema dozvolu za lokaciju.');
    final known = await Geolocator.getLastKnownPosition(forceAndroidLocationManager: true);
    if (known != null) {
      _remember(known.latitude, known.longitude);
      // za udaljenost do radnje dovoljno sveže, a ne čeka se GPS
      if (!fresh && DateTime.now().difference(known.timestamp) < const Duration(minutes: 2)) return LocationResult(last);
    }
    try {
      final p = await Geolocator.getCurrentPosition(
          // sam GPS telefona: Google-ov provajder bi prvo tražio da se uključi „Location Accuracy“
          locationSettings: AndroidSettings(
              accuracy: fresh ? LocationAccuracy.high : LocationAccuracy.medium, forceLocationManager: true, timeLimit: const Duration(seconds: 15)));
      _remember(p.latitude, p.longitude);
      return LocationResult(last);
    } catch (e) {
      return LocationResult(last, last == null ? 'Telefon još nema signal za lokaciju.' : null);
    }
  }

  /// Poslednja poznata lokacija, bez pitanja i bez paljenja GPS-a: da se odmah zna koje su radnje blizu.
  static Future<void> warm() async {
    try {
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) return;
      if (last == null) {
        final at = (await SharedPreferences.getInstance()).getString('place')?.split(',').map(double.tryParse).toList();
        if (at case [final lat?, final lon?]) _last = LatLng(lat, lon);
      }
      final p = await Geolocator.getLastKnownPosition(forceAndroidLocationManager: true).timeout(const Duration(seconds: 1));
      if (p != null) _remember(p.latitude, p.longitude);
    } catch (e) {
      debugPrint('poslednja lokacija: $e'); // cene se tada računaju za celu Srbiju
    }
  }

  static double km(LatLng a, double lat, double lon) =>
      Geolocator.distanceBetween(a.latitude, a.longitude, lat, lon) / 1000;

  /// radnje u radijusu (0 = sve), sortirane po udaljenosti
  static List<(Store, double?)> nearby(List<Store> stores, LatLng? pos, double radiusKm) {
    final out = <(Store, double?)>[];
    for (final s in stores) {
      final d = pos == null ? null : km(pos, s.lat, s.lon);
      if (radiusKm > 0 && d != null && d > radiusKm) continue;
      out.add((s, d));
    }
    out.sort((a, b) => (a.$2 ?? 0).compareTo(b.$2 ?? 0));
    return out;
  }
}
