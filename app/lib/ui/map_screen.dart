import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';
import 'package:vector_tile_renderer/vector_tile_renderer.dart' as vtr;

import '../app_state.dart';
import '../data/location.dart';
import '../data/models.dart';
import 'theme.dart';
import 'widgets.dart';

/// Mapa izabranih radnji (vektorska mapa OpenFreeMap, podaci OpenStreetMap). Sa [productId] prikazuje cenu tog proizvoda po radnji.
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
  List<Store> _stores = [];
  Map<int, Offer> _priceByFormat = {};
  Map<int, Offer> _cheapestByChain = {};
  LatLng? _me = Locator.last;
  String? _problem;
  Future<bool> Function()? _fix;
  late final AppLifecycleListener _lifecycle;
  bool _ready = false;
  bool _far = true; // udaljen pogled: tačke umesto logotipa

  static const _serbia = LatLng(44.2, 20.9);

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
    super.dispose();
  }

  Future<void> _locate({bool ask = true}) async {
    final r = await Locator.current(ask: ask);
    if (!mounted) return;
    setState(() {
      _me = r.pos;
      _problem = r.problem;
      _fix = r.fix;
    });
    if (r.pos != null && _ready) _map.move(r.pos!, 13);
  }

  Future<void> _load() async {
    final db = app.store.db;
    if (db == null) return;
    final sel = app.settings.selectedFormatIds(db);
    var chainIds = app.settings.selectedChainIds(db);
    if (widget.onlyChainId != null) chainIds = {widget.onlyChainId!};
    var stores = await db.stores(chainIds);
    final byFormat = <int, Offer>{}, byChain = <int, Offer>{};
    if (widget.productId != null) {
      for (final o in await db.offers(widget.productId!)) {
        if (!sel.contains(o.formatId)) continue;
        byFormat[o.formatId] = o;
        final c = byChain[o.chain.id];
        if (c == null || o.effective < c.effective) byChain[o.chain.id] = o;
      }
      // samo radnje koje imaju taj proizvod
      stores = stores.where((s) => byChain[s.chainId] != null).toList();
    }
    if (mounted) {
      setState(() {
        _stores = stores;
        _priceByFormat = byFormat;
        _cheapestByChain = byChain;
      });
    }
  }

  /// cena u cenovniku te radnje ako se zna kojoj vrsti radnje pripada, inače najniža u lancu
  Offer? _offerFor(Store s) => _priceByFormat[s.formatId] ?? _cheapestByChain[s.chainId];

  void _showStore(Store s) {
    final db = app.store.db!;
    final c = db.chains[s.chainId]!;
    final o = _offerFor(s);
    final d = _me == null ? null : Locator.km(_me!, s.lat, s.lon);
    final name = s.name.isEmpty ? c.name : s.name;
    final address = [s.address, s.city].where((x) => x.isNotEmpty).join(', ');
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(side, 0, side, side),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              ChainLogo(c, size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: ctx.txt.titleLarge),
                  Text([if (d != null) fmtKm(d), if (address.isNotEmpty) address].join(', '),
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
            gapM,
            FilledButton(
              onPressed: () =>
                  openUrl(ctx, 'geo:${s.lat},${s.lon}?q=${s.lat},${s.lon}(${Uri.encodeComponent(name)})'),
              child: const Text('Vodi me tamo'),
            ),
          ]),
        ),
      ),
    );
  }

  static const _radii = [0.0, 2.0, 5.0, 10.0, 25.0];

  @override
  Widget build(BuildContext context) {
    final db = app.store.db!;
    final radius = app.settings.radiusKm;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final visible = (_me != null && radius > 0)
        ? _stores.where((s) => Locator.km(_me!, s.lat, s.lon) <= radius).toList()
        : [..._stores];
    final prices = [for (final s in visible) ?_offerFor(s)?.effective];
    // najjeftinije se crtaju poslednje, da ih druge oznake ne prekriju
    visible.sort((a, b) => (_offerFor(b)?.effective ?? 0).compareTo(_offerFor(a)?.effective ?? 0));
    final cheapest = prices.isEmpty ? null : prices.reduce((a, b) => a < b ? a : b);
    return Scaffold(
      appBar: AppBar(title: Text(widget.title ?? 'Mapa'), actions: [
        if (_me != null)
          PopupMenuButton<double>(
            tooltip: 'Koliko daleko',
            initialValue: radius,
            onSelected: app.settings.setRadius,
            itemBuilder: (_) => [
              for (final r in _radii) PopupMenuItem(value: r, child: Text(r == 0 ? 'Sve radnje' : 'Do ${r.round()} km')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: side, vertical: 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(radius == 0 ? 'Sve radnje' : 'Do ${radius.round()} km',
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
        onPressed: _locate,
        child: const Icon(Icons.my_location),
      ),
      body: Stack(children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: _me ?? Locator.last ?? _serbia,
            initialZoom: (_me ?? Locator.last) != null ? 13 : 7,
            onMapReady: () {
              _ready = true;
              final far = _map.camera.zoom < 11;
              if (far != _far) setState(() => _far = far);
            },
            onPositionChanged: (cam, _) {
              final far = cam.zoom < 11;
              if (far != _far) setState(() => _far = far);
            },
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
            MarkerLayer(markers: [
              for (final s in visible)
                Marker(
                  point: LatLng(s.lat, s.lon),
                  width: _far ? 28 : (widget.productId != null ? 112 : 44),
                  height: _far ? 28 : 44,
                  child: GestureDetector(
                    onTap: () => _showStore(s),
                    child: _far
                        ? _dot(db.chains[s.chainId]!, _offerFor(s), cheapest)
                        : _pin(db.chains[s.chainId]!, _offerFor(s), cheapest),
                  ),
                ),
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
        if (_problem != null || visible.isEmpty)
          Positioned(
            left: 12,
            right: 12,
            top: 12,
            child: Material(
              color: context.cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                child: Row(children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text([
                        ?_problem,
                        if (visible.isEmpty)
                          _stores.isEmpty
                              ? (app.settings.selected.isEmpty
                                  ? 'Izaberi radnje u kojima kupuješ, pa će se videti ovde.'
                                  : 'Za ove lance nema lokacija na mapi.')
                              : 'Nema tvojih radnji do ${radius.round()} km.',
                      ].join('\n')),
                    ),
                  ),
                  if (_problem != null && _fix != null) TextButton(onPressed: _fix, child: const Text('Uključi')),
                ]),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _dot(Chain c, Offer? o, double? cheapest) {
    final best = o != null && cheapest != null && o.effective <= cheapest;
    return Center(
      child: Container(
        width: best ? 16 : 12,
        height: best ? 16 : 12,
        decoration: BoxDecoration(
          color: o == null ? c.color : (best ? const Color(0xFF17803D) : const Color(0xFF7A817C)),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 1.5),
        ),
      ),
    );
  }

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
