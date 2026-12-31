import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/categories.dart';
import '../data/db.dart';
import '../data/models.dart';
import '../data/web_shops.dart';
import '../main.dart';
import 'agent_screen.dart';
import 'category_screen.dart';
import 'product_screen.dart';
import 'settings_screen.dart';
import 'theme.dart';
import 'web_product_screen.dart';
import 'widgets.dart';

Future<void> openProduct(BuildContext context, int id) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => ProductScreen(productId: id)));

/// Početni ekran: pretraga, kategorije i sniženja. Dok u polju ima teksta, ispod su rezultati.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> with TabScreen {
  @override
  int get tab => 0;
  final _focus = FocusNode();
  final _scroll = ScrollController();
  Timer? _debounce, _webTimer;
  String _shown = ''; // upit čiji su rezultati prikazani
  List<ProductHit> _hits = [];
  List<ProductHit> _deals = [], _dealsNear = [];
  List<ProductHit> _favs = [];
  List<WebProduct> _web = [];
  List<WebShopError> _webErrors = [];
  bool _webLoading = false;
  String _webQuery = '';
  int _seq = 0;
  String _last = '';

  @override
  void initState() {
    super.initState();
    searchText.addListener(_onText);
    app.settings.addListener(changed);
    app.store.addListener(changed);
    _loadDeals();
    _loadFavs();
  }

  @override
  void dispose() {
    searchText.removeListener(_onText);
    app.settings.removeListener(changed);
    app.store.removeListener(changed);
    _debounce?.cancel();
    _webTimer?.cancel();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _dealsFor = '', _favsFor = '';
  String _key(PriceDb db) =>
      '${db.builtAt}${app.settings.selectedFormatIds(db).toList()..sort()}${app.settings.nearbyFormatIds(db).toList()..sort()}';

  /// promenjen izbor radnji ili nova baza
  @override
  void refresh() {
    if (!mounted || app.store.db == null) return;
    setState(() {});
    _loadFavs();
    final key = _key(app.store.db!);
    if (key == _dealsFor) return; // napredak preuzimanja javlja promenu stotinu puta
    _loadDeals();
    if (searchText.text.trim().isNotEmpty) _searchLocal();
  }

  Future<void> _loadDeals() async {
    final db = app.store.db;
    if (db == null) return;
    final key = _dealsFor = _key(db);
    final mine = app.settings.selectedFormatIds(db);
    final d = await db.deals(mine);
    final n = await db.deals(app.settings.nearbyFormatIds(db), than: mine);
    if (!mounted || key != _dealsFor) return;
    setState(() {
      _deals = d;
      _dealsNear = n;
    });
  }

  Future<void> _loadFavs() async {
    final db = app.store.db;
    if (db == null) return;
    final favs = app.settings.favorites;
    final key = '${_key(db)}${favs.keys.join(',')}';
    if (key == _favsFor) return;
    _favsFor = key;
    final sel = app.settings.selectedFormatIds(db);
    final out = <ProductHit>[
      for (final e in favs.entries.toList().reversed) // poslednje dodato prvo
        ?await db.resolve(e.key, e.value, sel),
    ];
    await db.withBest(out, sel);
    if (mounted && key == _favsFor) setState(() => _favs = out);
  }

  void _onText() {
    if (searchText.text == _last) return; // samo pomeren kursor
    _last = searchText.text;
    _debounce?.cancel();
    _webTimer?.cancel();
    setState(() {
      if (_last.trim().isEmpty) {
        _shown = _webQuery = '';
        _hits = [];
        _web = [];
        _webErrors = [];
        _webLoading = false;
        _seq++;
      }
    });
    if (_last.trim().isNotEmpty) _debounce = Timer(const Duration(milliseconds: 220), _searchLocal);
  }

  Set<String> get _webShops => {
        for (final s in ['gigatron', 'uspon'])
          if (app.settings.isSelected(s)) s,
      };

  Future<void> _searchLocal() async {
    final db = app.store.db!;
    final q = searchText.text.trim();
    final seq = ++_seq;
    final hits = await db.search(q, app.settings.selectedFormatIds(db), fav: app.settings.favorites.keys.toSet());
    if (!mounted || seq != _seq) return;
    if (_scroll.hasClients && q != _shown) _scroll.jumpTo(0);
    setState(() {
      _hits = hits;
      _shown = q;
    });
    // nema ga u tvojim marketima, pa je verovatno tehnika: pitaj sajtove čim korisnik stane sa kucanjem
    if (hits.every((h) => h.best == null) && q.length >= 3) _webTimer = Timer(const Duration(milliseconds: 700), () => _searchWeb(q));
  }

  /// inače se tehnika traži tek na „Traži“ sa tastature, da se sajtu ne šalje upit za svako slovo
  Future<void> _searchWeb(String q) async {
    if (q.length < 2 || _webShops.isEmpty || (_webQuery == q && _webErrors.isEmpty)) return;
    setState(() {
      _webLoading = true;
      _webQuery = q;
      _web = [];
      _webErrors = [];
    });
    final (res, errs) = await searchWeb(q, _webShops);
    sortWeb(res, q);
    if (!mounted || _webQuery != q) return;
    for (final e in errs) {
      debugPrint('tehnika: $e');
    }
    setState(() {
      _web = res;
      _webErrors = errs;
      _webLoading = false;
    });
  }

  void _submit(String v) {
    final q = v.trim();
    if (q.isEmpty) return;
    app.settings.addRecent(q);
    _searchLocal();
    _searchWeb(q);
  }

  void _use(String q) {
    searchText.value = TextEditingValue(text: q, selection: TextSelection.collapsed(offset: q.length));
    _submit(q);
    _focus.unfocus();
  }

  Future<void> _open(ProductHit h) async {
    _focus.unfocus();
    await app.settings.addRecent(searchText.text);
    if (mounted) await openProduct(context, h.id);
  }

  @override
  Widget build(BuildContext context) {
    final empty = searchText.text.trim().isEmpty;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(side, 8, 4, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: searchText,
                  focusNode: _focus,
                  textInputAction: TextInputAction.search,
                  // engleska tastatura bi inače „jogurt“ na „Traži“ pretvorila u „yogurt“
                  autocorrect: false,
                  enableSuggestions: false,
                  onSubmitted: _submit,
                  decoration: InputDecoration(
                    hintText: 'Traži mleko, kafu, laptop…',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: empty
                        ? null
                        : IconButton(
                            tooltip: 'Obriši',
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              searchText.clear();
                              _focus.requestFocus();
                            }),
                  ),
                ),
              ),
              if (app.settings.aiReady)
                IconButton(
                  tooltip: 'Pitaj AI',
                  icon: const Icon(Icons.auto_awesome_outlined),
                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AgentScreen())),
                ),
              IconButton(
                tooltip: 'Opcije',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
              ),
            ]),
          ),
          Expanded(child: empty ? _home(context) : _results(context)),
        ]),
      ),
    );
  }

  Widget _home(BuildContext context) {
    final recent = app.settings.recent;
    return ListView(
      key: const PageStorageKey('home'),
      padding: const EdgeInsets.only(bottom: 24),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        const PricesAge(),
        if (app.settings.selected.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(side, 8, side, 8),
            child: FilledButton(onPressed: () => currentTab.value = 3, child: const Text('Izaberi radnje u kojima kupuješ')),
          ),
        if (recent.isNotEmpty)
          SizedBox(
            height: 48 * MediaQuery.textScalerOf(context).scale(1).clamp(1, 1.4),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: side),
              itemCount: recent.length,
              separatorBuilder: (_, _) => gapS,
              itemBuilder: (_, i) => Center(child: ActionChip(label: Text(recent[i]), onPressed: () => _use(recent[i]))),
            ),
          ),
        if (_favs.isNotEmpty) ...[
          const SectionTitle('Omiljeno'),
          SizedBox(
            // slika, cena i dva reda naziva; raste sa veličinom slova
            height: FavoriteCard.width + 16 + MediaQuery.textScalerOf(context).scale(74),
            child: ListView.separated(
              key: const PageStorageKey('omiljeno'),
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: side),
              itemCount: _favs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (_, i) => FavoriteCard(_favs[i], onTap: () => openProduct(context, _favs[i].id)),
            ),
          ),
          gapM,
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(side, 8, side, 0),
          child: GridView.count(
            crossAxisCount: 3,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 1.05,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final g in categoryGroups)
                CategoryTile(g,
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CategoryScreen(group: g)))),
            ],
          ),
        ),
        for (final (title, list) in [
          ('Najveća sniženja u tvojim radnjama', _deals),
          ('Sniženja u drugim radnjama blizu tebe', _dealsNear),
        ]) ...[
          if (list.isNotEmpty) SectionTitle(title),
          for (final (i, h) in list.indexed) ...[
            if (i > 0) const RowLine(),
            ProductTile(h, onTap: () => openProduct(context, h.id)),
          ],
        ],
      ],
    );
  }

  Widget _results(BuildContext context) {
    final db = app.store.db!;
    final q = searchText.text.trim();
    final tehno = db.chainBySlug('tehnomanija');
    final showTehno = tehno?.searchUrl != null && app.settings.isSelected('tehnomanija');
    final searching = _shown != q;
    final nothing = !searching && _hits.isEmpty && !_webLoading && _web.isEmpty;
    final mine = _hits.where((h) => h.best != null).toList(), other = _hits.where((h) => h.best == null).toList();
    final names = [for (final s in _webShops) db.chainBySlug(s)?.name ?? s].join(' i ');
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.only(bottom: 24),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        for (final (i, h) in mine.indexed) ...[
          if (i > 0) const RowLine(),
          ProductTile(h, onTap: () => _open(h)),
        ],
        if (nothing)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 48, 32, 16),
            child: Column(children: [
              Text('Nema rezultata za „$q“', textAlign: TextAlign.center, style: context.txt.titleLarge),
              gapS,
              Text(
                  _webShops.isEmpty && !showTehno
                      ? 'Probaj kraću reč. Za tehniku izaberi Gigatron ili Uspon u Radnjama.'
                      : 'Probaj kraću reč ili drugi naziv.',
                  textAlign: TextAlign.center,
                  style: context.txt.bodyMedium?.copyWith(color: context.boje.muted)),
            ]),
          ),
        if (_webLoading || _web.isNotEmpty || _webErrors.isNotEmpty) const SectionTitle('Tehnika'),
        if (_webLoading)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: side, vertical: 12),
            child: Row(children: [
              const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 12),
              Expanded(child: Text('Tražim na sajtu $names')),
            ]),
          ),
        for (final (i, w) in _web.indexed) ...[
          if (i > 0) const RowLine(),
          WebProductTile(w,
              chain: db.chainBySlug(w.shop),
              shopName: db.chainBySlug(w.shop)?.name ?? w.shop,
              onTap: () =>
                  Navigator.push(context, MaterialPageRoute(builder: (_) => WebProductScreen(product: w)))),
        ],
        for (final e in _webErrors)
          e.blocked
              ? _More('Otvori na sajtu ${db.chainBySlug(e.shop)?.name ?? e.shop}', Icons.open_in_new,
                  () => openUrl(context, shopSearchUrl(e.shop, q)))
              : ErrorLine('${db.chainBySlug(e.shop)?.name ?? e.shop} trenutno ne odgovara.', retry: () => _searchWeb(q)),
        if (!searching && _webShops.isNotEmpty && _webQuery != q && mine.isNotEmpty)
          _More('Traži i na sajtu $names', Icons.search, () => _searchWeb(q)),
        if (showTehno && !searching)
          _More('Otvori na sajtu Tehnomanija', Icons.open_in_new,
              () => openUrl(context, tehno!.searchUrl!.replaceAll('{q}', Uri.encodeComponent(q)))),
        if (other.isNotEmpty) const SectionTitle('U ostalim radnjama'),
        for (final (i, h) in other.indexed) ...[
          if (i > 0) const RowLine(),
          ProductTile(h, onTap: () => _open(h)),
        ],
      ],
    );
  }
}

class _More extends StatelessWidget {
  final String text;
  final IconData icon;
  final VoidCallback onTap;
  const _More(this.text, this.icon, this.onTap);
  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: side),
        title: Text(text, style: context.txt.titleSmall?.copyWith(color: context.cs.primary)),
        trailing: Icon(icon, size: 20, color: context.cs.primary),
        onTap: onTap,
      );
}

/// Od kada su cene; tu se vidi i preuzimanje novih, a na mobilnom internetu dugme sa veličinom.
class PricesAge extends StatelessWidget {
  const PricesAge({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.store,
        builder: (context, _) {
          final s = app.store;
          final built = s.builtAt;
          if (built == null) return const SizedBox.shrink();
          final style = context.txt.bodyMedium?.copyWith(color: context.boje.muted);
          final busy = s.progress != null;
          final old = DateTime.now().difference(built).inDays >= 3;
          final text = busy
              ? 'Preuzimam nove cene, ${(s.progress! * 100).round()}%'
              : 'Cene od ${shortDate(built)}'.replaceFirst('od danas', 'su današnje').replaceFirst('od juče', 'su jučerašnje');
          // stare cene bez objašnjenja izgledaju kao kvar aplikacije
          final why = old && !busy ? s.error ?? s.checkError : null;
          return Padding(
            padding: const EdgeInsets.fromLTRB(side, 0, 4, 0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Row(children: [
                Expanded(
                    child: Text(why == null ? text : '$text $why',
                        style: old && !busy ? style?.copyWith(color: context.cs.error) : style)),
                if (why != null && !s.updateAvailable)
                  TextButton(onPressed: app.downloadPrices, child: const Text('Ponovo')),
                if (!busy && s.updateAvailable)
                  TextButton(
                    onPressed: app.downloadPrices,
                    child: Text(s.remoteMb == null ? 'Preuzmi nove' : 'Preuzmi nove (${s.remoteMb!.round()} MB)'),
                  ),
              ]),
            ),
          );
        },
      );
}
