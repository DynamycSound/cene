import 'package:flutter/foundation.dart';

import 'data/db_store.dart';
import 'data/images.dart';
import 'data/location.dart';
import 'data/settings.dart';
import 'data/shopping_list.dart';

/// Globalno stanje aplikacije (jednostavno – aplikacija ima jednog korisnika i jednu bazu).
class AppState {
  final settings = AppSettings();
  final store = DbStore();
  final list = ShoppingList();

  Future<void> init() async {
    await settings.load();
    await list.load();
    await ProductImages.instance.load();
    await Locator.warm();
    await store.openExisting();
  }

  /// Pri povratku u aplikaciju: možda si sada u drugom gradu, pa važe cene drugih radnji.
  Future<void> checkPlace() async {
    final db = store.db;
    if (db == null) return;
    final before = settings.selectedFormatIds(db);
    await Locator.warm();
    if (identical(db, store.db) && !setEquals(before, settings.selectedFormatIds(db))) settings.placeChanged();
  }

  /// Kao [Locator.current], a kad se nađeš na drugom mestu i spisak, sniženja i radnje odmah važe za njega.
  Future<LocationResult> locate({bool ask = true, bool fresh = false}) async {
    final before = Locator.last;
    final r = await Locator.current(ask: ask, fresh: fresh);
    final now = r.pos;
    if (now != null && (before == null || Locator.km(before, now.latitude, now.longitude) > 0.5)) settings.placeChanged();
    return r;
  }

  /// Pogledaj da li ima novih cena. Ako na sačuvanoj adresi više nema ničega, a na podrazumevanoj ima, prelazi na nju.
  Future<void> checkPrices() async {
    try {
      await store.fetchManifest(settings.dbUrl);
    } catch (e) {
      if (!settings.customDbUrl) rethrow;
      debugPrint('cene na ${settings.dbUrl}: $e');
      await store.fetchManifest(defaultDbUrl); // bez interneta i ovo pukne, pa sačuvana adresa ostaje
      await settings.setDbUrl('');
    }
  }

  /// Dugme „Preuzmi“ ili „Pokušaj ponovo“. Razlog neuspeha je u [DbStore.error].
  Future<bool> downloadPrices() async {
    try {
      await checkPrices();
    } catch (e) {
      debugPrint('provera novih cena: $e'); // preuzimanje ispod prijavljuje istu grešku korisniku
    }
    return store.download(settings.dbUrl);
  }
}

final app = AppState();
