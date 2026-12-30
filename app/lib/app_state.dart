import 'package:flutter/foundation.dart';

import 'data/db_store.dart';
import 'data/images.dart';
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
    await store.openExisting();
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
