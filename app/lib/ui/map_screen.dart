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
  LatLng? _me;
  String? _problem;
  Future<bool> Function()? _fix;
  late final AppLifecycleListener _lifecycle;
  bool _ready = false;

  static const _serbia = LatLng(44.2, 20.9);

  // svetla, mirna podloga bez kućnih brojeva i oznaka radnji – na njoj se vide samo naše radnje
  static const _styleUrl = 'https://tiles.openfreemap.org/styles/positron';
  static Future<Style>? _style;
  late Future<Style> _styleFuture = _style ??= _loadStyle();

  void _retryStyle() => setState(() => _styleFuture = _style = _loadStyle());

  /// Stil sa nazivima samo latinicom: originalni ispisuje „Čačak Чачак“ (latinica + ćirilica).
  static Future<Style> _loadStyle() async {
    final base = await StyleReader(uri: _styleUrl).read();
    final r = await http.get(Uri.parse(_styleUrl));
    if (r.statusCode != 200) throw http.ClientException('stil mape: HTTP ${r.statusCode}', Uri.parse(_styleUrl));
    final json = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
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
      if (_me == null) _locate();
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

  Future<void> _locate() async {
    final r = await Locator.current();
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
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              ChainLogo(c, size: 32),
              const SizedBox(width: 10),
              Expanded(child: Text(s.name.isEmpty ? c.name : s.name, style: Theme.of(ctx).textTheme.titleLarge)),
            ]),
            const SizedBox(height: 4),
            Text([s.address, s.city].where((x) => x.isNotEmpty).join(', ')),
            if (d != null) Text('${d.toStringAsFixed(1)} km od tebe'),
            if (s.formatId != null && db.formatName(s.formatId!) != null) Text('Vrsta radnje: ${db.formatName(s.formatId!)}'),
            if (o != null) ...[
              const SizedBox(height: 8),
              Row(children: [Expanded(child: Text(widget.title ?? '')), PriceText(o)]),
            ],
            const SizedBox(height: 12),
            FilledButton.icon(
              icon: const Icon(Icons.directions),
              label: const Text('Navigacija'),
              onPressed: () => openUrl(ctx,
                  'geo:${s.lat},${s.lon}?q=${s.lat},${s.lon}(${Uri.encodeComponent(s.name.isEmpty ? c.name : s.name)})'),
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final db = app.store.db!;
    final radius = app.settings.radiusKm;
    final visible = (_me != null && radius > 0)
        ? _stores.where((s) => Locator.km(_me!, s.lat, s.lon) <= radius).toList()
        : _stores;
    final prices = [for (final s in visible) ?_offerFor(s)?.effective];
    final cheapest = prices.isEmpty ? null : prices.reduce((a, b) => a < b ? a : b);
    return Scaffold(
      appBar: AppBar(title: Text(widget.title ?? 'Mapa radnji')),
      floatingActionButton: FloatingActionButton.small(
        tooltip: 'Moja lokacija',
        onPressed: _locate,
        child: const Icon(Icons.my_location),
      ),
      body: Stack(children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: _me ?? Locator.last ?? _serbia,
            initialZoom: (_me ?? Locator.last) != null ? 13 : 7,
            onMapReady: () => _ready = true,
            backgroundColor: const Color(0xFFF2F3F0),
            maxZoom: 19,
            minZoom: 6,
            interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
          ),
          children: [
            FutureBuilder<Style>(
              future: _styleFuture,
              builder: (context, snap) {
                final st = snap.data;
                if (snap.hasError) {
                  return Center(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Flexible(child: Text('Mapa nije učitana (nema interneta?).')),
                          TextButton(onPressed: _retryStyle, child: const Text('Pokušaj ponovo')),
                        ]),
                      ),
                    ),
                  );
                }
                if (st == null) return const SizedBox.shrink();
                return VectorTileLayer(theme: st.theme, sprites: st.sprites, tileProviders: st.providers);
              },
            ),
            MarkerLayer(markers: [
              for (final s in visible)
                Marker(
                  point: LatLng(s.lat, s.lon),
                  width: widget.productId != null ? 104 : 40,
                  height: 40,
                  child: GestureDetector(
                    onTap: () => _showStore(s),
                    child: _pin(db.chains[s.chainId]!, _offerFor(s), cheapest),
                  ),
                ),
              if (_me != null)
                Marker(
                  point: _me!,
                  width: 44,
                  height: 44,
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
                  ),
                ),
            ]),
            // licenca traži navođenje izvora: sklopljeno u malo (i) dugme, kao u MapLibre aplikacijama
            RichAttributionWidget(
              showFlutterMapAttribution: false,
              alignment: AttributionAlignment.bottomLeft,
              attributions: [
                TextSourceAttribution('OpenFreeMap', onTap: () => openUrl(context, 'https://openfreemap.org')),
                TextSourceAttribution('© OpenMapTiles', onTap: () => openUrl(context, 'https://openmaptiles.org')),
                TextSourceAttribution('© OpenStreetMap saradnici',
                    onTap: () => openUrl(context, 'https://www.openstreetmap.org/copyright')),
              ],
            ),
          ],
        ),
        if (_problem != null || visible.isEmpty)
          Positioned(
            left: 12,
            right: 12,
            top: 12,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  Expanded(
                    child: Text([
                      ?_problem,
                      if (visible.isEmpty)
                        _stores.isEmpty
                            ? 'Nema radnji na mapi za izabrane lance (lokacije su iz OpenStreetMap-a).'
                            : 'Nema radnji u radijusu od ${radius.round()} km.',
                    ].join('\n')),
                  ),
                  if (_problem != null && _fix != null) TextButton(onPressed: _fix, child: const Text('Uključi')),
                ]),
              ),
            ),
          ),
      ]),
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
          color: best ? const Color(0xFF188038) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: _shadow,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          ClipRRect(borderRadius: BorderRadius.circular(13), child: ChainLogo(c, size: 26)),
          const SizedBox(width: 6),
          Text(fmtPrice(o.effective).replaceAll(' din', ''),
              style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
      ),
    );
  }
}
