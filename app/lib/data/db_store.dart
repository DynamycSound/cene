import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'db.dart';

const supportedSchema = 2;

/// Drži otvorenu bazu i zna da skine novu sa GitHub Release-a.
class DbStore extends ChangeNotifier {
  PriceDb? db;
  double? progress; // 0..1 dok traje preuzimanje
  String? error; // rečenica za korisnika
  String? errorDetail; // tehnički razlog, prikazuje se samo u Opcijama
  String? checkError; // zašto poslednja provera novih cena nije uspela
  String? remoteBuiltAt;
  double? remoteMb;

  Future<String> _path() async => p.join(await getDatabasesPath(), 'cene.sqlite');
  Future<File> _nextFile() async => File(p.join(await getDatabasesPath(), 'cene.next.sqlite'));

  Future<void> openExisting() async {
    final path = await _path();
    final next = await _nextFile();
    try {
      // preuzeta je dok je korisnik gledao proizvod, pa čeka od prošlog puta
      if (next.existsSync()) await next.rename(path);
      if (!File(path).existsSync()) return;
      final d = await PriceDb.open(path);
      if (d.schema != supportedSchema) {
        // baza iz starije verzije aplikacije nema nove kolone – mora nova
        await d.close();
        db = null;
      } else {
        db = d;
      }
    } catch (e) {
      error = 'Sačuvane cene su oštećene, treba ih ponovo preuzeti.';
      errorDetail = '$e';
      db = null;
    }
    notifyListeners();
  }

  DateTime? get builtAt => DateTime.tryParse(db?.builtAt ?? '')?.toLocal();

  /// manifest.json je pored baze u istom Release-u
  Future<Map<String, dynamic>?> fetchManifest(String dbUrl) async {
    final url = dbUrl.replaceFirst(RegExp(r'cene\.sqlite\.gz$'), 'manifest.json');
    final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw HttpException('manifest: HTTP ${r.statusCode}', uri: Uri.parse(url));
    final m = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    remoteBuiltAt = m['built_at'] as String?;
    remoteMb = (m['gz_mb'] as num?)?.toDouble();
    checkError = null;
    notifyListeners();
    return m;
  }

  void checkFailed(Object e) {
    debugPrint('provera novih cena: $e');
    checkError = _human(e);
    notifyListeners();
  }

  bool get updateAvailable =>
      db != null && remoteBuiltAt != null && remoteBuiltAt!.compareTo(db!.builtAt) > 0;

  /// mobilni internet (ili hotspot): velika baza se tada ne preuzima bez pitanja
  static Future<bool> metered() async {
    try {
      return await const MethodChannel('rs.cene/net').invokeMethod<bool>('metered') ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return true;
    }
  }

  String _human(Object e) => switch (e) {
        SocketException() || http.ClientException() || TimeoutException() =>
          'Nema veze sa internetom. Proveri vezu i pokušaj ponovo.',
        HttpException() => 'Cene trenutno nisu dostupne na serveru. Pokušaj ponovo za nekoliko minuta.',
        FileSystemException() => 'Telefon nema dovoljno slobodnog mesta za cene (treba oko 150 MB).',
        StateError() => 'Za ove cene treba novija verzija aplikacije.',
        _ => 'Preuzimanje cena nije uspelo. Pokušaj ponovo.',
      };

  /// Vrati true ako je nova baza preuzeta; inače je razlog u [error] (prikazuje se korisniku).
  /// [install] = odmah zameni staru. Bez toga čeka [installPending], jer se sa bazom menjaju id-evi
  /// proizvoda i radnji, pa otvoren ekran proizvoda ne sme da je dobije usred gledanja.
  Future<bool> download(String dbUrl, {bool Function()? install}) async {
    if (progress != null) return false;
    progress = 0;
    error = errorDetail = null;
    notifyListeners();
    final dir = await getDatabasesPath();
    await Directory(dir).create(recursive: true);
    final gz = File(p.join(dir, 'cene.download.gz'));
    final tmp = File(p.join(dir, 'cene.new.sqlite'));
    final client = http.Client();
    try {
      final resp = await client.send(http.Request('GET', Uri.parse(dbUrl))).timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw HttpException('HTTP ${resp.statusCode}', uri: Uri.parse(dbUrl));
      }
      final total = resp.contentLength ?? 0;
      var got = 0;
      final sink = gz.openWrite();
      await for (final chunk in resp.stream.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0 && got / total - progress! >= 0.01) {
          progress = got / total;
          notifyListeners();
        }
      }
      await sink.close();
      await gz.openRead().transform(gzip.decoder).pipe(tmp.openWrite());

      // proveri novu bazu pre nego što zameni staru
      final check = await PriceDb.open(tmp.path);
      final schema = check.schema;
      final n = check.chains.length;
      await check.close();
      if (schema != supportedSchema || n == 0) throw StateError('šema baze $schema, aplikacija zna $supportedSchema');
      await tmp.rename((await _nextFile()).path);
      checkError = null;
      if (install == null || install()) await installPending();
      return true;
    } catch (e) {
      debugPrint('preuzimanje baze: $e');
      error = _human(e);
      errorDetail = '$e';
      return false;
    } finally {
      client.close();
      progress = null;
      if (gz.existsSync()) gz.deleteSync();
      if (tmp.existsSync()) tmp.deleteSync();
      notifyListeners();
    }
  }

  Future<void> installPending() async {
    final next = await _nextFile();
    if (!next.existsSync()) return;
    // db ostaje postavljen do kraja (bez notifyListeners između), da UI ne skoči na ekran za preuzimanje
    await db?.close();
    final path = await _path();
    await deleteDatabase(path); // zatvara i briše staru (sqflite drži keš otvorenih baza)
    await next.rename(path);
    db = await PriceDb.open(path);
    notifyListeners();
  }
}
