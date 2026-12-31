import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'db.dart';
import 'location.dart';

const defaultModel = 'openrouter/free';
const defaultDbUrl = 'https://github.com/DynamycSound/cene/releases/download/db/cene.sqlite.gz';

/// Podešavanja korisnika. Izbor radnji se čuva po lancu ("maxi|"), ne po id-u,
/// jer se id-evi menjaju pri svakom novom buildu baze. Lanac se bira ceo, a cene se uzimaju iz cenovnika njegovih radnji u blizini.
class AppSettings extends ChangeNotifier {
  final _secure = const FlutterSecureStorage();
  late SharedPreferences _p;

  Set<String> selected = {};
  bool aiEnabled = false;
  String modelId = defaultModel;
  String? apiKey;
  bool allShops = true; // mapa: sve radnje ili samo izabrani lanci
  double radiusKm = 0; // 0 = cela Srbija
  String dbUrl = defaultDbUrl;
  /// poslednje pretrage, najnovija prva
  List<String> recent = [];
  /// omiljeni proizvodi: barkod -> naziv, redom kojim su dodati
  Map<String, String> favorites = {};
  int stops = 0; // spisak: koliko radnji da se obiđe, 0 = predloži sam

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    // ranije se biralo po formatu („maxi|Mega Maxi“) – svodi se na lanac
    selected = {for (final k in _p.getStringList('selected') ?? <String>[]) key(k.split('|').first)};
    aiEnabled = _p.getBool('ai') ?? false;
    modelId = _p.getString('model') ?? defaultModel;
    radiusKm = _p.getDouble('radius') ?? 0;
    allShops = _p.getBool('all_shops') ?? true;
    dbUrl = _p.getString('db_url') ?? defaultDbUrl;
    if (customDbUrl && (isLocalUrl(dbUrl) || isOurRepo(dbUrl))) {
      // adresa sa testiranja preko kabla ili pogrešno ukucana naša adresa („release/download“ umesto
      // „releases/download“): tamo nema ničega, pa se cene nikad ne bi osvežile
      dbUrl = defaultDbUrl;
      await _p.remove('db_url');
    }
    recent = _p.getStringList('recent') ?? [];
    favorites = {for (final f in _p.getStringList('favorites') ?? <String>[]) f.split('|').first: f.split('|').skip(1).join('|')};
    stops = _p.getInt('stops') ?? 0;
    apiKey = await _secure.read(key: 'openrouter_key');
  }

  bool get aiReady => aiEnabled && (apiKey?.isNotEmpty ?? false);

  static bool isLocalUrl(String url) {
    final h = Uri.tryParse(url)?.host ?? '';
    return h.isEmpty || h == 'localhost' || h.startsWith('127.') || h == '10.0.2.2';
  }

  /// adresa na našem GitHub-u: ispravna je samo jedna, [defaultDbUrl]
  static bool isOurRepo(String url) =>
      url.toLowerCase().contains(RegExp(r'^https?://(www\.)?github\.com/dynamycsound/cene(/|$)'));

  Future<void> addRecent(String q) async {
    final v = q.trim();
    if (v.length < 2) return;
    recent = [v, ...recent.where((r) => r.toLowerCase() != v.toLowerCase())].take(8).toList();
    await _p.setStringList('recent', recent);
  }

  /// vraća true kad je proizvod sada omiljen
  Future<bool> toggleFavorite(String ean, String name) async {
    final on = !favorites.containsKey(ean);
    favorites = {for (final e in favorites.entries) if (e.key != ean) e.key: e.value, if (on) ean: name};
    notifyListeners();
    await _p.setStringList('favorites', [for (final e in favorites.entries) '${e.key}|${e.value}']);
    return on;
  }

  Future<void> setStops(int v) async {
    stops = v;
    notifyListeners();
    await _p.setInt('stops', v);
  }

  Future<void> clearRecent() async {
    recent = [];
    await _p.remove('recent');
    notifyListeners();
  }

  static String key(String slug) => '$slug|';

  bool isSelected(String slug) => selected.contains(key(slug));

  Future<void> setSelected(Iterable<String> keys, bool on) async {
    if (on) {
      selected.addAll(keys);
    } else {
      selected.removeAll(keys);
    }
    await _p.setStringList('selected', selected.toList());
    notifyListeners();
  }

  /// id-evi cenovnika izabranih lanaca koji važe u radnjama blizu tebe
  Set<int> selectedFormatIds(PriceDb db) {
    final far = db.farChains(Locator.last);
    final mine = {
      for (final f in db.usableFormats(Locator.last))
        if (isSelected(db.chains[db.formats[f]!.chainId]!.slug)) f,
    };
    final near = mine.where((f) => !far.contains(db.formats[f]!.chainId)).toSet();
    return near.isEmpty ? mine : near; // ako blizu nema nijedne izabrane, bolje i daleka nego prazno
  }

  /// cenovnici ostalih lanaca sa radnjom do 10 km: za sniženja koja vredi pogledati iako tamo inače ne kupuješ
  Set<int> nearbyFormatIds(PriceDb db) {
    final near = db.nearChains(Locator.last);
    return {
      for (final f in db.usableFormats(Locator.last))
        if (db.chains[db.formats[f]!.chainId]! case final c when near.contains(c.id) && !isSelected(c.slug)) f,
    };
  }

  /// lokacija se promenila toliko da važe drugi cenovnici: ekrani računaju ponovo
  void placeChanged() => notifyListeners();

  /// izabrani lanci (i web prodavnice)
  Set<int> selectedChainIds(PriceDb db) => {
        for (final c in db.chains.values)
          if (isSelected(c.slug)) c.id,
      };

  Future<void> setAi(bool v) async {
    aiEnabled = v;
    await _p.setBool('ai', v);
    notifyListeners();
  }

  Future<void> setModel(String v) async {
    modelId = v.trim().isEmpty ? defaultModel : v.trim();
    await _p.setString('model', modelId);
    notifyListeners();
  }

  Future<void> setApiKey(String? v) async {
    apiKey = (v == null || v.trim().isEmpty) ? null : v.trim();
    if (apiKey == null) {
      await _secure.delete(key: 'openrouter_key');
    } else {
      await _secure.write(key: 'openrouter_key', value: apiKey);
    }
    notifyListeners();
  }

  Future<void> setAllShops(bool v) async {
    allShops = v;
    notifyListeners();
    await _p.setBool('all_shops', v);
  }

  Future<void> setRadius(double v) async {
    radiusKm = v;
    await _p.setDouble('radius', v);
    notifyListeners();
  }

  bool get customDbUrl => dbUrl != defaultDbUrl;

  /// prazno = podrazumevana adresa; ona se ne pamti, pa važi i kad se u novoj verziji aplikacije promeni
  Future<void> setDbUrl(String v) async {
    dbUrl = v.trim().isEmpty ? defaultDbUrl : v.trim();
    if (customDbUrl) {
      await _p.setString('db_url', dbUrl);
    } else {
      await _p.remove('db_url');
    }
    notifyListeners();
  }
}
