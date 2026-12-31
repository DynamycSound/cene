import 'package:latlong2/latlong.dart';
import 'package:sqflite/sqflite.dart';

import '../util/fold.dart';
import 'categories.dart';
import 'location.dart';
import 'models.dart';

/// Lokalna baza cena (cene.sqlite koju pravi pipeline/GitHub Actions). Samo za čitanje.
class PriceDb {
  final Database db;
  final Map<int, Chain> chains = {};
  final Map<int, Format> formats = {};
  final Map<String, String> meta = {};
  final Map<int, List<Format>> formatsOfChain = {};
  /// zvaničan naziv kategorije -> id-evi u bazi
  final Map<String, Set<int>> categoryIds = {};
  final Map<int, String> _groupOf = {}; // kategorija -> sličica grupe

  /// sve radnje lanaca
  final List<Place> places = [];
  Set<int> _far = {};
  String _pop = 'p.n_chains'; // baza objavljena pre 30.12.2026. nema kolonu za popularnost
  Set<int> _usable = {};
  LatLng? _usableAt;
  Map<int, double> _chainKm = {}, _formatKm = {};

  PriceDb._(this.db);

  static Future<PriceDb> open(String path, {DatabaseFactory? factory}) async {
    final f = factory ?? databaseFactory;
    final db = await f.openDatabase(path, options: OpenDatabaseOptions(readOnly: true));
    final p = PriceDb._(db);
    await p._load();
    return p;
  }

  Future<void> close() => db.close();

  Future<void> _load() async {
    for (final r in await db.query('meta')) {
      meta[r['key'] as String] = (r['value'] ?? '') as String;
    }
    for (final r in await db.query('chains')) {
      final c = Chain(r['id'] as int, r['slug'] as String, r['name'] as String, r['kind'] as String,
          parseColor(r['color'] as String?), r['url'] as String?, r['search_url'] as String?);
      chains[c.id] = c;
    }
    for (final r in await db.query('formats')) {
      final f = Format(r['id'] as int, r['chain_id'] as int, r['name'] as String);
      formats[f.id] = f;
      formatsOfChain.putIfAbsent(f.chainId, () => []).add(f);
    }
    for (final r in await db.rawQuery('SELECT id, chain_id, format_id, lat, lon FROM stores')) {
      places.add(Place(r['id'] as int, r['chain_id'] as int, r['format_id'] as int?,
          LatLng((r['lat'] as num).toDouble(), (r['lon'] as num).toDouble())));
    }
    usableFormats(null);
    if ((await db.rawQuery('PRAGMA table_info(products)')).any((r) => r['name'] == 'pop')) _pop = 'p.pop';
    for (final r in await db.query('categories')) {
      final c = officialCategory((r['name'] ?? '') as String);
      if (c != null) categoryIds.putIfAbsent(c, () => {}).add(r['id'] as int);
    }
    for (final g in categoryGroups) {
      for (final n in g.categories) {
        for (final id in categoryIds[n] ?? const <int>{}) {
          _groupOf[id] = g.image;
        }
      }
    }
  }

  static const _nearKm = 10.0, farKm = 20.0;

  /// Cenovnici po kojima se stvarno može kupiti u radnji: oni koji važe blizu [pos] (10 km), a ako tu lanac nema radnju,
  /// cenovnik najbliže. Bez lokacije svi koji imaju bar jednu radnju. „Maxi Online“ i cenovnik radnje u drugom gradu
  /// inače bi dali cenu koje u radnji pored tebe nema. Kad se za lanac ne zna koja radnja ima koji cenovnik, važe svi.
  Set<int> usableFormats(LatLng? pos) {
    if (_usable.isNotEmpty && pos == _usableAt) return _usable;
    final near = <int, Set<int>>{}, all = <int, Set<int>>{};
    final closest = <int, (double, int)>{};
    final km = <int, double>{}, formatKm = <int, double>{};
    for (final Place(chainId: chain, formatId: format, :at) in places) {
      final d = pos == null ? 0.0 : Locator.km(pos, at.latitude, at.longitude);
      if (d < (km[chain] ?? double.infinity)) km[chain] = d;
      if (format == null) continue;
      all.putIfAbsent(chain, () => {}).add(format);
      if (d < (formatKm[format] ?? double.infinity)) formatKm[format] = d;
      if (pos == null) continue;
      if (d <= _nearKm) near.putIfAbsent(chain, () => {}).add(format);
      if (d < (closest[chain]?.$1 ?? double.infinity)) closest[chain] = (d, format);
    }
    _usableAt = pos;
    _chainKm = pos == null ? const {} : km;
    _formatKm = pos == null ? const {} : formatKm;
    _far = {for (final e in km.entries) if (e.value > farKm) e.key};
    return _usable = {
      for (final e in formatsOfChain.entries)
        ...near[e.key] ?? (closest[e.key] != null ? {closest[e.key]!.$2} : all[e.key] ?? {for (final f in e.value) f.id}),
    };
  }

  /// Lanci čija je i najbliža radnja predaleko (20 km): niko ne ide u drugi grad zbog piva jeftinijeg 10 dinara.
  Set<int> farChains(LatLng? pos) {
    usableFormats(pos);
    return _far;
  }

  /// km do najbliže radnje svakog lanca i svakog cenovnika; prazno bez lokacije
  (Map<int, double> chains, Map<int, double> formats) nearest(LatLng? pos) {
    usableFormats(pos);
    return (_chainKm, _formatKm);
  }

  /// lanci sa radnjom do 10 km
  Set<int> nearChains(LatLng? pos) => {for (final e in nearest(pos).$1.entries) if (e.value <= _nearKm) e.key};

  String get builtAt => meta['built_at'] ?? '';
  int get schema => int.tryParse(meta['schema'] ?? '') ?? 0;

  Chain? chainBySlug(String slug) {
    for (final c in chains.values) {
      if (c.slug == slug) return c;
    }
    return null;
  }

  /// ime cenovnika unutar lanca, null kad lanac ima samo jedan
  String? formatName(int formatId) {
    final f = formats[formatId];
    if (f == null || (formatsOfChain[f.chainId]?.length ?? 1) <= 1) return null;
    return prettyName(f.name);
  }

  /// „MERCATOR“ -> „Mercator“, „UNIVEREXPORT - M“ -> „Univerexport - M“; mešovita slova ostaju
  static String prettyName(String s) => s != s.toUpperCase()
      ? s
      : s.split(' ').map((w) => w.length <= 1 ? w : w[0] + w.substring(1).toLowerCase()).join(' ');

  /// cena sa akcijom ako akcija važi danas
  static String _effSql(int today) =>
      'CASE WHEN pr.sale_price < pr.price AND (pr.sale_from IS NULL OR pr.sale_from <= $today) '
      'AND (pr.sale_to IS NULL OR pr.sale_to >= $today) THEN pr.sale_price ELSE pr.price END';

  String _chainOfSelected(Set<int> selected) {
    final known = selected.where(formats.containsKey).toList();
    if (known.isEmpty) return 'NULL';
    return 'CASE pr.format_id ${known.map((f) => 'WHEN $f THEN ${formats[f]!.chainId}').join(' ')} END';
  }

  static String _ids(Iterable<int> ids) => ids.isEmpty ? '-1' : ids.join(',');

  ProductHit _hit(Map<String, Object?> r) => ProductHit(
        id: r['id'] as int,
        ean: (r['ean'] ?? '') as String,
        name: (r['name'] ?? '') as String,
        brand: (r['brand'] ?? '') as String,
        unit: (r['unit'] ?? '') as String,
        image: r['image'] as String?,
        imageBig: r['image_big'] as String?,
        group: _groupOf[r['category_id']],
        nChains: (r['n_chains'] ?? 0) as int,
        bestSelected: (r['best_sel'] as num?)?.toDouble(),
        bestAll: ((r['best_all'] ?? 0) as num).toDouble(),
        offers: (r['n_offers'] ?? 0) as int,
      );

  String _hitSelect(Set<int> selected) {
    final eff = _effSql(todayInt());
    return 'SELECT p.id, p.ean, p.name, p.brand, p.unit, p.image, p.image_big, p.category_id, p.n_chains, '
        'MIN(CASE WHEN pr.format_id IN (${_ids(selected)}) THEN $eff END) AS best_sel, '
        'COALESCE(MIN(CASE WHEN pr.format_id IN (${_ids(_usable)}) THEN $eff END), MIN($eff)) AS best_all, '
        // broj različitih izabranih lanaca (Maxi i Mega Maxi su jedan lanac); format→lanac je ugrađen u upit,
        // JOIN na formats bi naterao SQLite na ~15× sporiji plan
        'COUNT(DISTINCT ${_chainOfSelected(selected)}) AS n_offers '
        'FROM products p JOIN prices pr ON pr.product_id = p.id ';
  }

  /// Pretraga po rečima (sve reči moraju da postoje), bez obzira na dijakritike i pismo.
  /// Proizvodi dostupni u izabranim radnjama idu prvi.
  /// [fav] = barkodovi omiljenih: kad odgovaraju upitu, idu na vrh.
  Future<List<ProductHit>> search(String query, Set<int> selected, {int limit = 60, Set<String> fav = const {}}) async {
    final q = query.trim().split(' ').map((w) => _alias[fold(w)] ?? w).join(' ');
    final digits = q.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 8 && digits.length == q.replaceAll(' ', '').length) {
      final rows = await db.rawQuery(
          '${_hitSelect(selected)} WHERE p.ean = ? GROUP BY p.id', [digits.replaceFirst(RegExp(r'^0+'), '')]);
      return withBest(rows.map(_hit).toList(), selected);
    }
    final toks = searchTokens(q);
    if (toks.isEmpty) return [];
    final where = toks.map((_) => 'p.search LIKE ?').join(' AND ');
    // rang: koliko celih reči upita se javlja kao reč u nazivu (search je ' '-odvojen)
    final words = queryWords(q);
    final whole = words.map((_) => "((' ' || p.search || ' ') LIKE ?)").join(' + ');
    // „mleko“ znači obično mleko: čokoladno, kiselo, u prahu… idu posle, osim ako su baš tražena
    final other = [
      for (final w in _variants[words.firstOrNull ?? ''] ?? const <String>[])
        if (!words.any((q) => q.startsWith(w))) w,
    ];
    final variant = other.isEmpty ? '' : "(${other.map((w) => "(' ' || p.search) LIKE '% $w%'").join(' OR ')}), ";
    final args = <Object>[...toks.map((t) => '%$t%'), ...words.map((w) => '% $w %'), '${toks.first}%'];
    final rows = await db.rawQuery(
        '${_hitSelect(selected)} WHERE $where GROUP BY p.id '
        // popularnije prvo; naziv koji počinje traženom rečju ima prednost, ali ne nad nečim što kupuju svi
        'ORDER BY best_sel IS NULL, ${_favSql(fav)}($whole) DESC, $variant$_pop + (p.search LIKE ?) * 250 DESC, length(p.name) '
        'LIMIT $limit',
        args);
    return withBest(rows.map(_hit).toList(), selected);
  }

  static String _favSql(Set<String> fav) =>
      fav.isEmpty ? '' : "p.ean NOT IN (${fav.map((e) => "'${e.replaceAll("'", "''")}'").join(',')}), ";

  /// ljudi traže „piletina“, a na pakovanju piše „pileći file“
  static const _alias = {'piletina': 'pile', 'svinjetina': 'svinj', 'junetina': 'june', 'curetina': 'cure', 'jaje': 'jaja'};

  /// druge vrste onoga što se obično misli pod tom rečju
  static const _variants = {
    'pile': _pets, 'svinj': _pets, 'june': _pets, 'cure': _pets, 'riba': _pets, 'losos': _pets, 'tunjevina': _pets,
    'mleko': ['cok', 'kakao', 'jagod', 'vanil', 'kisel', 'prah', 'soj', 'badem', 'ovs', 'kokos', 'kozje', 'lice', 'telo', 'sunc', 'cisc'],
    'voda': ['kolonj', 'lice', 'usta', 'toalet', 'destil', 'micel', 'ruz', 'oksigen', 'parfem', 'gazir'],
    'ulje': ['motor', 'telo', 'kosu', 'lice', 'masaz', 'etar', 'bebi', 'baby', 'tunj', 'brad', 'sard'],
    'kafa': ['3u1', '2u1', '3in1', '3 in', 'keks', 'sladoled', 'kaps'],
    'jaja': ['cok', 'kinder', 'iznen', 'uskr', 'testen'],
    'secer': ['vanil', 'prah', 'bez', 'bombon'],
  };

  static const _pets = ['mack', 'pse', 'psa', 'pas ', 'hrana', 'poslastic', 'kaska'];

  /// dopuni proizvode najpovoljnijom ponudom iz izabranih radnji (logo i akcija u listi)
  Future<List<ProductHit>> withBest(List<ProductHit> hits, Set<int> selected) async {
    final all = await offersFor(hits.map((h) => h.id));
    for (final h in hits) {
      h.best = (all[h.id] ?? const <Offer>[]).where((o) => selected.contains(o.formatId)).firstOrNull;
    }
    return hits;
  }

  /// Proizvodi iz kategorija koje se prodaju u izabranim radnjama: omiljeni, pa ono što se najviše kupuje.
  Future<List<ProductHit>> byCategory(Iterable<String> names, Set<int> selected, {int limit = 120, Set<String> fav = const {}}) async {
    final ids = {for (final n in names) ...?categoryIds[n]};
    if (ids.isEmpty || selected.isEmpty) return [];
    final rows = await db.rawQuery(
        '${_hitSelect(selected)} WHERE p.id IN (SELECT id FROM products WHERE category_id IN (${_ids(ids)}) '
        'ORDER BY ${_favSql(fav).replaceAll('p.ean', 'ean')}${_pop.substring(2)} DESC LIMIT ${limit * 6}) GROUP BY p.id HAVING best_sel IS NOT NULL '
        'ORDER BY ${_favSql(fav)}$_pop DESC LIMIT $limit');
    return withBest(rows.map(_hit).toList(), selected);
  }

  /// Prava sniženja: akcija koja važi danas, a proizvod nije jeftiniji nigde među [selected], ni među [than].
  Future<List<ProductHit>> deals(Set<int> selected, {int limit = 8, Set<int> than = const {}}) async {
    final cats = {for (final g in categoryGroups) for (final n in g.categories) ...?categoryIds[n]};
    if (selected.isEmpty || cats.isEmpty) return [];
    final t = todayInt();
    final rows = await db.rawQuery(
        'SELECT pr.product_id id, MIN(pr.sale_price / pr.price) r FROM prices pr JOIN products p ON p.id = pr.product_id '
        'WHERE pr.format_id IN (${_ids(selected)}) AND pr.sale_price BETWEEN pr.price * 0.4 AND pr.price * 0.8 '
        'AND (pr.sale_from IS NULL OR pr.sale_from <= $t) AND pr.sale_to >= $t '
        'AND p.n_chains >= 8 AND p.category_id IN (${_ids(cats)}) GROUP BY pr.product_id ORDER BY $_pop DESC LIMIT ${limit * 8}');
    final ids = [for (final r in rows) r['id'] as int];
    if (ids.isEmpty) return [];
    final hits = (await db.rawQuery('${_hitSelect(selected)} WHERE p.id IN (${_ids(ids)}) GROUP BY p.id')).map(_hit).toList();
    await withBest(hits, {...selected, ...than});
    hits.removeWhere((h) => h.best == null || !selected.contains(h.best!.formatId) || !h.best!.onSale || h.best!.salePrice! > h.best!.price * 0.8);
    double ratio(ProductHit h) => h.best!.salePrice! / h.best!.price;
    // slični proizvodi (isti brend) ne treba da zauzmu ceo spisak
    hits.sort((a, b) => ratio(a).compareTo(ratio(b)));
    final perBrand = <String, int>{};
    return hits.where((h) => (perBrand[h.brand] = (perBrand[h.brand] ?? 0) + 1) <= 2 || h.brand.isEmpty).take(limit).toList();
  }

  Future<ProductHit?> product(int id, Set<int> selected) async {
    final rows = await db.rawQuery('${_hitSelect(selected)} WHERE p.id = ? GROUP BY p.id', [id]);
    return rows.isEmpty ? null : _hit(rows.first);
  }

  Future<List<ProductHit>> byEan(String ean, Set<int> selected) async {
    final rows = await db.rawQuery('${_hitSelect(selected)} WHERE p.ean = ? GROUP BY p.id', [ean]);
    return rows.map(_hit).toList();
  }

  /// Proizvod sa spiska ili iz omiljenih. Isti barkod može da nosi više proizvoda (komad i kutija): isti naziv,
  /// inače onaj koji drži najviše lanaca.
  Future<ProductHit?> resolve(String ean, String name, Set<int> selected) async {
    final ps = await byEan(ean, selected);
    if (ps.isEmpty) return null;
    final same = ps.where((p) => p.name == name).toList();
    return (same.isEmpty ? ps : same).reduce((a, b) => b.nChains > a.nChains ? b : a);
  }

  /// Sve ponude za proizvode, od najjeftinije (po ceni koja važi danas).
  Future<Map<int, List<Offer>>> offersFor(Iterable<int> productIds) async {
    final out = <int, List<Offer>>{};
    if (productIds.isEmpty) return out;
    final rows = await db.rawQuery(
        'SELECT * FROM prices pr WHERE pr.product_id IN (${_ids(productIds)})');
    for (final r in rows) {
      final fid = r['format_id'] as int;
      final f = formats[fid];
      if (f == null) continue;
      final o = Offer(
        productId: r['product_id'] as int,
        formatId: fid,
        chain: chains[f.chainId]!,
        formatName: formatName(fid),
        price: (r['price'] as num).toDouble(),
        unitPrice: (r['unit_price'] as num?)?.toDouble(),
        salePrice: (r['sale_price'] as num?)?.toDouble(),
        saleFrom: r['sale_from'] as int?,
        saleTo: r['sale_to'] as int?,
        date: r['date'] as int?,
      );
      out.putIfAbsent(o.productId, () => []).add(o);
    }
    for (final l in out.values) {
      l.sort((a, b) => a.effective.compareTo(b.effective));
    }
    return out;
  }

  Future<List<Offer>> offers(int productId) async => (await offersFor([productId]))[productId] ?? [];

  Future<List<Store>> stores(Set<int> chainIds) async {
    if (chainIds.isEmpty) return [];
    return [for (final r in await db.rawQuery('SELECT * FROM stores WHERE chain_id IN (${_ids(chainIds)})')) _store(r)];
  }

  Future<Store?> store(int id) async => (await db.rawQuery('SELECT * FROM stores WHERE id = ?', [id])).map(_store).firstOrNull;

  static Store _store(Map<String, Object?> r) => Store(r['id'] as int, r['chain_id'] as int, r['format_id'] as int?,
      toLatin((r['name'] ?? '') as String), toLatin((r['address'] ?? '') as String), toLatin((r['city'] ?? '') as String),
      (r['lat'] as num).toDouble(), (r['lon'] as num).toDouble());

  /// Radnje bez cenovnika između dve tačke (jugozapad i severoistok): mapa čita samo deo koji se gleda.
  Future<List<OtherStore>> otherStores(LatLng sw, LatLng ne) => readOthers(db, sw, ne);

  /// Baza objavljena pre 30.12.2026. nema tu tabelu, pa je spisak prazan.
  static Future<List<OtherStore>> readOthers(Database db, LatLng sw, LatLng ne) async {
    final t = await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type='table' AND name='other_stores'");
    if (t.isEmpty) return [];
    return [
      for (final r in await db.rawQuery('SELECT * FROM other_stores WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?',
          [sw.latitude, ne.latitude, sw.longitude, ne.longitude]))
        OtherStore(r['kind'] as String, toLatin((r['name'] ?? '') as String), toLatin((r['address'] ?? '') as String),
            toLatin((r['city'] ?? '') as String), (r['lat'] as num).toDouble(), (r['lon'] as num).toDouble()),
    ];
  }
}
