import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';
import 'package:vector_tile_renderer/vector_tile_renderer.dart' as vtr;

import '../app_state.dart';
import '../data/db.dart';
import '../data/location.dart';
import '../data/models.dart';
import '../data/settings.dart';
import '../main.dart';
import 'map_layout.dart';
import 'theme.dart';
import 'widgets.dart';

/// Mapa svih radnji u okolini (vektorska mapa OpenFreeMap, podaci OpenStreetMap). Radnje lanaca imaju logo, ostale znak vrste.
/// Sa [productId] prikazuje samo radnje koje imaju taj proizvod, sa cenom.
class MapScreen extends StatefulWidget {
  final int? productId;
  final int? onlyChainId;
  final String? title;
  const MapScreen({super.key, this.productId, this.onlyChainId, this.title});
  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _map = MapController();
  ShopGrid _grid = ShopGrid([]);
  (PriceDb, String)? _gridFor;
  ShopGrid _others = ShopGrid([]); // radnje bez cenovnika, samo za [_othersIn]
  LatLngBounds? _othersIn;
  LatLngBounds? _region; // deo mape za koji su oznake raspoređene: prikaz i po jedan ekran okolo
  double _step = 0; // uvećanje na pola nivoa; za svako se raspored oznaka računa jednom
  (ShopGrid, ShopGrid, LatLngBounds?, double, bool, double, LatLng?)? _marksKey;
  List<MapMark> _marks = [];
  LatLng? _me = Locator.last;
  String? _problem;
  Future<bool> Function()? _fix;
  late final AppLifecycleListener _lifecycle;
  bool _ready = false;

  static const _serbia = LatLng(44.2, 20.9);

  bool get _general => widget.productId == null && widget.onlyChainId == null;
  double get _nearZoom => _general ? 15 : 13;

  // svetla, mirna podloga bez kućnih brojeva i oznaka radnji – na njoj se vide samo naše radnje
  static String _styleUrl(bool dark) => 'https://tiles.openfreemap.org/styles/${dark ? 'dark' : 'positron'}';
  static final _styles = <bool, Future<Style>>{};
  static const _lift = ColorFilter.matrix([2.1, 0, 0, 0, 4, 0, 2.1, 0, 0, 6, 0, 0, 2.1, 0, 5, 0, 0, 0, 1, 0]);

  void _retryStyle(bool dark) => setState(() => _styles[dark] = _loadStyle(_styleUrl(dark)));

  /// Stil sa nazivima samo latinicom: originalni ispisuje „Čačak Чачак“ (latinica + ćirilica).
  static Future<Style> _loadStyle(String url) async {
    final base = await StyleReader(uri: url).read();
    final r = await http.get(Uri.parse(url));
    if (r.statusCode != 200) throw http.ClientException('stil mape: HTTP ${r.statusCode}', Uri.parse(url));
    final json = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    json['id'] = url; // ključ keša pločica: bez njega tamna i svetla mapa dele iste slike
    for (final l in (json['layers'] as List).cast<Map<String, dynamic>>()) {
      final layout = l['layout'] as Map<String, dynamic>?;
      if (layout != null && jsonEncode(layout['text-field']).contains('name:nonlatin')) {
        layout['text-field'] = [
          'coalesce', ['get', 'name:sr-Latn'], ['get', 'name:latin'], ['get', 'name'],
        ];
      }
    }
    return Style(theme: vtr.ThemeReader().read(json), providers: base.providers, sprites: base.sprites);
  }

  @override
  void initState() {
    super.initState();
    app.settings.addListener(_load);
    if (_general) currentTab.addListener(_load);
    // posle povratka iz podešavanja lokacije pokušaj ponovo
    _lifecycle = AppLifecycleListener(onResume: () {
      if (_me == null) _locate(ask: false);
    });
    _load();
    _locate();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    app.settings.removeListener(_load);
    currentTab.removeListener(_load);
    super.dispose();
  }

  Future<void> _locate({bool ask = true, bool fresh = false}) async {
    final r = await Locator.current(ask: ask, fresh: fresh);
    if (!mounted) return;
    setState(() {
      _me = r.pos;
      _problem = r.problem;
      _fix = r.fix;
    });
    if (r.pos != null && _ready) _map.move(r.pos!, _nearZoom);
  }

  Future<void> _load() async {
    final db = app.store.db;
    if (db == null || !mounted) return;
    // dok se gleda druga kartica mapa ne računa ništa; stigne kad se otvori
    if (_general && currentTab.value != 2) return;
    final mine = app.settings.selectedChainIds(db);
    final key = (db, (mine.toList()..sort()).join(','));
    if (key == _gridFor) return setState(() {}); // samo „Sve radnje“ ili udaljenost
    if (_gridFor?.$1 != db) _othersIn = null;
    _gridFor = key;
    final one = widget.onlyChainId;
    final byFormat = <int, Offer>{}, byChain = <int, Offer>{};
    if (widget.productId != null) {
      final usable = db.usableFormats(Locator.last);
      for (final o in await db.offers(widget.productId!)) {
        byFormat[o.formatId] = o;
        if (!usable.contains(o.formatId)) continue;
        final c = byChain[o.chain.id];
        if (c == null || o.effective < c.effective) byChain[o.chain.id] = o;
      }
    }
    final shops = [
      for (final s in db.places)
        // na mapi proizvoda samo radnje koje ga imaju; cena je iz cenovnika te radnje, a ako se on ne zna, najniža u lancu
        if (one == null || s.chainId == one)
          if (s.formatId == null ? byChain[s.chainId] : byFormat[s.formatId] case final o when o != null || widget.productId == null)
            MapShop.chain(s, offer: o, mine: mine.contains(s.chainId)),
    ];
    // od najvažnije: najjeftinija, izabrani lanci, ostali lanci
    final sorted = shops.indexed.toList()
      ..sort((a, b) {
        final p = (a.$2.offer?.effective ?? 0).compareTo(b.$2.offer?.effective ?? 0);
        if (p != 0) return p;
        return a.$2.mine == b.$2.mine ? a.$1.compareTo(b.$1) : (a.$2.mine ? -1 : 1);
      });
    if (!mounted || key != _gridFor) return;
    setState(() => _grid = ShopGrid([for (final (_, s) in sorted) s]));
    _loadOthers();
  }

  /// Apoteke, pekare i ostale radnje bez cenovnika: samo za deo mape koji se gleda, i tek kad se vidi kraj grada.
  Future<void> _loadOthers() async {
    final db = app.store.db, region = _region;
    if (!_general || !app.settings.allShops || db == null || region == null || _step < othersFrom) return;
    if (_othersIn?.containsBounds(region) ?? false) return;
    _othersIn = region;
    final found = await db.otherStores(region.southWest, region.northEast);
    if (!mounted || _othersIn != region) return; // mapa je u međuvremenu pomerena
    setState(() => _others = ShopGrid([for (final o in found) MapShop.other(o)]));
  }

  /// sve radnje ili samo izabrani lanci; na mapi jednog lanca pitanja nema
  bool get _all => app.settings.allShops || widget.onlyChainId != null;

  bool _shown(MapShop s, double radius) =>
      (_all || s.mine) && (radius == 0 || _me == null || Locator.km(_me!, s.at.latitude, s.at.longitude) <= radius);

  /// raspored oznaka; ponovo se računa samo kad se promeni nešto od čega zavisi
  List<MapMark> _layout(double radius) {
    final region = _region;
    if (region == null) return const [];
    final key = (_grid, _others, region, _step, _all, radius, radius > 0 ? _me : null);
    if (key == _marksKey) return _marks;
    _marksKey = key;
    return _marks = layoutMarks([
      for (final s in _grid.within(region))
        if (_shown(s, radius)) s,
      if (_general && _all && _step >= othersFrom) ..._others.within(region),
    ], _step);
  }

  void _moved(MapCamera cam) {
    final step = (cam.zoom * 2).floor() / 2;
    final view = cam.visibleBounds;
    if (step == _step && (_region?.containsBounds(view) ?? false)) return;
    final h = view.north - view.south, w = view.east - view.west;
    setState(() {
      _step = step;
      _region = LatLngBounds(LatLng((view.south - h).clamp(-85, 85), (view.west - w).clamp(-180, 180)),
          LatLng((view.north + h).clamp(-85, 85), (view.east + w).clamp(-180, 180)));
    });
    _loadOthers();
  }

  /// Dodir na tačku: najbliža u krugu prsta. Oznake sa logotipom hvataju dodir same.
  void _tapDot(TapPosition tap, LatLng _) {
    final at = tap.relative;
    if (at == null) return;
    MapShop? best;
    var d = 24.0;
    for (final m in _marks) {
      if (m.kind != MarkKind.dot) continue;
      final k = (_map.camera.latLngToScreenOffset(m.shop.at) - at).distance;
      if (k < d) (d, best) = (k, m.shop);
    }
    if (best != null) _showShop(best);
  }

  Future<void> _showShop(MapShop shop) async {
    final db = app.store.db!;
    final s = shop.place == null ? null : await db.store(shop.place!.id), other = shop.other;
    if (!mounted || s == null && other == null) return;
    final c = s == null ? null : db.chains[s.chainId]!;
    final o = shop.offer;
    final d = _me == null ? null : Locator.km(_me!, shop.at.latitude, shop.at.longitude);
    final kind = storeKinds[other?.kind] ?? '';
    final own = s?.name ?? other!.name;
    final name = own.isNotEmpty ? own : (c?.name ?? kind);
    final address = [s?.address ?? other!.address, s?.city ?? other!.city].where((x) => x.isNotEmpty).join(', ');
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(side, 0, side, side),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              c != null ? ChainLogo(c, size: 48) : _kindIcon(other!.kind, 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: ctx.txt.titleLarge),
                  Text(
                      [
                        if (other != null && own.isNotEmpty && !own.toLowerCase().contains(kind.toLowerCase())) kind,
                        if (d != null) fmtKm(d),
                        if (address.isNotEmpty) address,
                      ].join(', '),
                      style: ctx.txt.bodyMedium?.copyWith(color: ctx.boje.muted)),
                ]),
              ),
            ]),
            if (o != null) ...[
              gapM,
              Row(children: [
                Expanded(child: Text(widget.title ?? '', maxLines: 2, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: 12),
                PriceText(o),
              ]),
            ],
            if (other != null) ...[
              gapM,
              Text(other.kind == 'brza_hrana' ? 'Brza hrana nema zvaničan cenovnik.' : 'Ova radnja ne objavljuje cene.', style: ctx.txt.bodyMedium),
            ],
            gapM,
            FilledButton(
              onPressed: () {
                final p = '${shop.at.latitude},${shop.at.longitude}';
                openUrl(ctx, 'geo:$p?q=$p(${Uri.encodeComponent(name)})');
              },
              child: const Text('Vodi me tamo'),
            ),
            if (c != null && !shop.mine)
              TextButton(
                onPressed: () {
                  app.settings.setSelected([AppSettings.key(c.slug)], true);
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text('${c.name} je sada među tvojim radnjama.')));
                },
                child: Text('Dodaj ${c.name} u moje radnje'),
              ),
          ]),
        ),
      ),
    );
  }

  static const _radii = [0.0, 2.0, 5.0, 10.0, 25.0];

  @override
  Widget build(BuildContext context) {
    final radius = _general ? 0.0 : app.settings.radiusKm;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final marks = _layout(radius);
    final cheapest = _cheapest(radius);
    return Scaffold(
      appBar: AppBar(title: Text(widget.title ?? 'Mapa'), actions: [
        if (_me != null && !_general)
          PopupMenuButton<double>(
            tooltip: 'Koliko daleko',
            initialValue: radius,
            onSelected: app.settings.setRadius,
            itemBuilder: (_) => [
              for (final r in _radii) PopupMenuItem(value: r, child: Text(r == 0 ? 'Cela Srbija' : 'Do ${r.round()} km')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: side, vertical: 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(radius == 0 ? 'Cela Srbija' : 'Do ${radius.round()} km',
                    style: context.txt.titleSmall?.copyWith(color: context.cs.primary)),
                Icon(Icons.expand_more, size: 20, color: context.cs.primary),
              ]),
            ),
          ),
      ]),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Moja lokacija',
        elevation: 2,
        backgroundColor: context.cs.surfaceContainerLow,
        foregroundColor: context.cs.primary,
        onPressed: () => _locate(fresh: true),
        child: const Icon(Icons.my_location),
      ),
      body: Stack(children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: _me ?? Locator.last ?? _serbia,
            initialZoom: (_me ?? Locator.last) != null ? _nearZoom : 7,
            onMapReady: () {
              _ready = true;
              _moved(_map.camera);
            },
            onPositionChanged: (cam, _) => _moved(cam),
            onTap: _tapDot,
            backgroundColor: dark ? const Color(0xFF0E0E0E) : const Color(0xFFF2F3F0),
            maxZoom: 19,
            minZoom: 6,
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
          ),
          children: [
            FutureBuilder<Style>(
              future: _styles[dark] ??= _loadStyle(_styleUrl(dark)),
              builder: (context, snap) {
                final st = snap.data;
                if (st == null) return const SizedBox.shrink();
                final layer = VectorTileLayer(theme: st.theme, sprites: st.sprites, tileProviders: st.providers);
                // tamni stil je skoro crn; ulice se pojačaju da se vide i napolju
                return dark ? ColorFiltered(colorFilter: _lift, child: layer) : layer;
              },
            ),
            // tačke su na jednom platnu, bez posebnog dela ekrana za svaku
            CircleLayer(circles: [for (final m in marks) if (m.kind == MarkKind.dot) _dot(m.shop, cheapest)]),
            MarkerLayer(markers: [
              for (final m in marks) if (m.kind != MarkKind.dot) _marker(m, cheapest),
              if (_me != null)
                Marker(
                  point: _me!,
                  width: 44,
                  height: 44,
                  child: IgnorePointer(
                      child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: Colors.blue.withValues(alpha: 0.18), shape: BoxShape.circle),
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: const Color(0xFF1A73E8),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 3),
                        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
                      ),
                    ),
                  )),
                ),
            ]),
            // licenca traži navođenje izvora: sklopljeno u malo (i) dugme, kao u MapLibre aplikacijama
            RichAttributionWidget(
              showFlutterMapAttribution: false,
              alignment: AttributionAlignment.bottomLeft,
              openButton: (context, open) => IconButton(
                  tooltip: 'Izvori mape', onPressed: open, icon: Icon(Icons.info_outline, size: 20, color: context.boje.muted)),
              attributions: [
                TextSourceAttribution('OpenFreeMap', onTap: () => openUrl(context, 'https://openfreemap.org')),
                TextSourceAttribution('© OpenMapTiles', onTap: () => openUrl(context, 'https://openmaptiles.org')),
                TextSourceAttribution('© OpenStreetMap saradnici',
                    onTap: () => openUrl(context, 'https://www.openstreetmap.org/copyright')),
              ],
            ),
          ],
        ),
        FutureBuilder<Style>(
          future: _styles[dark],
          builder: (context, snap) {
            if (!snap.hasError || snap.connectionState != ConnectionState.done) return const SizedBox.shrink();
            debugPrint('mapa: ${snap.error}');
            return Positioned(
              left: 12,
              right: 12,
              bottom: 88,
              child: Material(
                color: context.cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
                child: ErrorLine('Mapa nije učitana. Proveri internet.', retry: () => _retryStyle(dark)),
              ),
            );
          },
        ),
        Positioned(left: 0, right: 0, top: 0, child: _top(context, !_grid.shops.any((s) => _shown(s, radius)), radius)),
      ]),
    );
  }

  /// „Sve radnje“ i, ispod, poruka kad nema lokacije ili nema šta da se prikaže
  Widget _top(BuildContext context, bool empty, double radius) {
    final none = !empty || _grid.shops.isEmpty && app.store.progress != null
        ? null
        : !_all && app.settings.selected.isEmpty
            ? 'Izaberi radnje u kojima kupuješ, pa će se videti ovde.'
            : radius > 0
                ? 'Nema radnji do ${radius.round()} km.'
                : 'Za ovaj izbor nema lokacija na mapi.';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (widget.onlyChainId == null)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Material(
            color: context.cs.surfaceContainerLow,
            elevation: 2,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => app.settings.setAllShops(!app.settings.allShops),
              child: Padding(
                padding: const EdgeInsets.only(left: 2, right: 16),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Checkbox(value: _all, onChanged: (v) => app.settings.setAllShops(v ?? true)),
                  Text('Sve radnje', style: context.txt.titleSmall),
                ]),
              ),
            ),
          ),
        ),
      if (_problem != null || none != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: Material(
            color: context.cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text([?_problem, ?none].join('\n')),
                  ),
                ),
                if (_problem != null && _fix != null) TextButton(onPressed: _fix, child: const Text('Uključi')),
              ]),
            ),
          ),
        ),
    ]);
  }

  /// najniža cena u okolini (10 km); zelena oznaka u drugom gradu ne pomaže
  double? _cheapest(double radius) {
    if (widget.productId == null) return null;
    final shown = _grid.shops.where((s) => _shown(s, radius)); // od najjeftinije
    final me = _me;
    final near = me == null ? null : shown.where((s) => Locator.km(me, s.at.latitude, s.at.longitude) <= 10).firstOrNull;
    return (near ?? shown.firstOrNull)?.offer?.effective;
  }

  Marker _marker(MapMark m, double? cheapest) {
    final s = m.shop;
    if (m.kind == MarkKind.cluster) {
      return Marker(
        point: m.center!,
        width: 64,
        height: 64,
        child: Semantics(
          button: true,
          label: 'Ovde: ${m.count}. Približi',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _map.move(m.center!, (_map.camera.zoom + 2).clamp(6, clusterBelow + 1)),
            child: Center(child: _cluster(m.count)),
          ),
        ),
      );
    }
    final chain = s.place == null ? null : app.store.db!.chains[s.place!.chainId]!;
    final size = switch (m.kind) {
      MarkKind.labeled => const Size(92, 64),
      _ => s.offer != null ? const Size(112, 44) : const Size.square(44),
    };
    // pomeraj: oznaka je veća za dvostruki pomeraj, a crta se u svom uglu
    final box = Size(size.width + 2 * m.shift.dx.abs(), size.height + 2 * m.shift.dy.abs());
    return Marker(
      point: s.at,
      width: box.width,
      height: box.height,
      child: Align(
        alignment: Alignment(m.shift.dx.sign, m.shift.dy.sign),
        child: SizedBox.fromSize(
          size: size,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _showShop(s),
            child: chain == null ? _otherMark(s.other!, m.kind) : _pin(chain, s.offer, cheapest),
          ),
        ),
      ),
    );
  }

  static const _kindIcons = {
    'apoteka': Icons.local_pharmacy_outlined,
    'market': Icons.storefront_outlined,
    'pice': Icons.liquor_outlined,
    'pekara': Icons.bakery_dining_outlined,
    'mesara': Icons.kebab_dining_outlined,
    'voce': Icons.eco_outlined,
    'drogerija': Icons.soap_outlined,
    'tehnika': Icons.devices_outlined,
    'kuca': Icons.handyman_outlined,
    'brza_hrana': Icons.lunch_dining_outlined,
    'kiosk': Icons.newspaper_outlined,
  };

  Widget _kindIcon(String kind, double size) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: context.cs.surfaceContainerLow,
          shape: BoxShape.circle,
          border: Border.all(color: context.cs.outlineVariant),
          boxShadow: size < 40 ? _shadow : null,
        ),
        child: Icon(_kindIcons[kind] ?? Icons.storefront_outlined, size: size * 0.6, color: context.cs.onSurface),
      );

  Widget _otherMark(OtherStore o, MarkKind kind) {
    if (kind == MarkKind.pin) return Center(child: _kindIcon(o.kind, 26));
    final halo = context.cs.surface;
    // ikonica je u sredini (tačno mesto), naziv ispod nje
    return Column(children: [
      const SizedBox(height: 19),
      _kindIcon(o.kind, 26),
      const SizedBox(height: 1),
      Text(o.name.isEmpty ? storeKinds[o.kind] ?? '' : o.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          textScaler: TextScaler.noScaling,
          style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w600, color: context.cs.onSurface, shadows: [
            for (final d in const [Offset(1, 0), Offset(-1, 0), Offset(0, 1), Offset(0, -1)])
              Shadow(color: halo, offset: d, blurRadius: 2),
          ])),
    ]);
  }

  CircleMarker _dot(MapShop s, double? cheapest) {
    final o = s.offer;
    if (s.other != null) return CircleMarker(point: s.at, radius: 3.5, color: context.boje.muted.withValues(alpha: 0.8));
    final best = o != null && cheapest != null && o.effective <= cheapest;
    return CircleMarker(
      point: s.at,
      radius: best ? 7 : 5,
      color: o == null ? app.store.db!.chains[s.place!.chainId]!.color : (best ? const Color(0xFF17803D) : const Color(0xFF7A817C)),
      borderStrokeWidth: 1.5,
      borderColor: Colors.white,
    );
  }

  Widget _cluster(int n) => Container(
        height: n < 10 ? 34 : (n < 100 ? 40 : 48),
        constraints: BoxConstraints(minWidth: n < 10 ? 34 : (n < 100 ? 40 : 48)),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: context.cs.primary, borderRadius: BorderRadius.circular(24), boxShadow: _shadow),
        child: Text('$n',
            textScaler: TextScaler.noScaling,
            style: TextStyle(color: context.cs.onPrimary, fontWeight: FontWeight.w800, fontSize: n < 100 ? 15 : 16)),
      );

  static const _shadow = [BoxShadow(color: Color(0x33000000), blurRadius: 6, offset: Offset(0, 2))];

  Widget _pin(Chain c, Offer? o, double? cheapest) {
    if (o == null) {
      return Center(
        child: Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), boxShadow: _shadow),
          child: ChainLogo(c, size: 32),
        ),
      );
    }
    final best = cheapest != null && o.effective <= cheapest;
    final fg = best ? Colors.white : const Color(0xFF1F2328);
    return Center(
      child: Container(
        height: 32,
        padding: const EdgeInsets.fromLTRB(3, 3, 10, 3),
        decoration: BoxDecoration(
          color: best ? const Color(0xFF17803D) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: _shadow,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          ClipRRect(borderRadius: BorderRadius.circular(13), child: ChainLogo(c, size: 26)),
          const SizedBox(width: 6),
          Text(fmtPrice(o.effective).replaceAll('\u00A0din', ''),
              textScaler: TextScaler.noScaling,
              style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 14)),
        ]),
      ),
    );
  }
}
