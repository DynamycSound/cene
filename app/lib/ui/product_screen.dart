import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../app_state.dart';
import '../data/location.dart';
import '../data/models.dart';
import 'map_screen.dart';
import 'theme.dart';
import 'widgets.dart';

/// Poređenje: gde je proizvod najjeftiniji u izabranim radnjama.
class ProductScreen extends StatefulWidget {
  final int productId;
  const ProductScreen({super.key, required this.productId});
  @override
  State<ProductScreen> createState() => _ProductScreenState();
}

class _ProductScreenState extends State<ProductScreen> {
  ProductHit? _p;
  List<Offer> _offers = [];
  Map<int, double> _nearestKm = {}; // chain_id -> km do najbliže radnje
  Map<int, double> _formatKm = {}; // format_id -> km do najbliže radnje sa tim cenovnikom
  bool _showOthers = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = app.store.db!;
    final p = await db.product(widget.productId, app.settings.selectedFormatIds(db));
    final offers = await db.offers(widget.productId);
    if (!mounted) return;
    setState(() {
      _p = p;
      _offers = offers;
    });
    // udaljenost se samo dopiše ako je dozvola već data; ovaj ekran za nju ne pita
    final loc = Locator.last ?? (await Locator.current(ask: false)).pos;
    if (loc == null || !mounted) return; // baza se posle zatvaranja ekrana može zameniti novom
    final stores = await db.stores({for (final o in offers) o.chain.id});
    if (!mounted) return;
    setState(() {
      _nearestKm = nearestByChain(stores, loc);
      _formatKm = nearestByFormat(stores, loc);
    });
  }

  /// do najbliže radnje u kojoj važi baš prikazana (najniža) cena lanca
  double? _km(ChainOffer c) {
    final d = [
      for (final o in c.offers)
        if (o.effective - c.best.effective < 0.01) ?_formatKm[o.formatId],
    ];
    return d.isEmpty ? _nearestKm[c.chain.id] : d.reduce((a, b) => a < b ? a : b);
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    if (p == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    final db = app.store.db!;
    final usable = db.usableFormats(Locator.last);
    final sel = app.settings.selectedFormatIds(db);
    final mine = groupByChain(_offers.where((o) => sel.contains(o.formatId)));
    var others = groupByChain(_offers.where((o) => usable.contains(o.formatId) && !sel.contains(o.formatId)));
    if (mine.isEmpty && others.isEmpty) others = groupByChain(_offers); // ima ga samo na sajtu ili u drugom delu Srbije
    final online = {
      for (final o in _offers)
        if (!usable.contains(o.formatId) && (o.formatName ?? '').toLowerCase().contains('online')) o.chain.id: o,
    };
    final open = _showOthers || mine.isEmpty;
    return Scaffold(
      appBar: AppBar(actions: [FavoriteButton(p.ean, p.name), gapS]),
      bottomNavigationBar: _AddBar(p),
      body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        // slika gore na sredini, ispod naziv, pa proizvođač
        Center(child: ProductImage(url: p.imageBig ?? p.image, ean: p.ean, group: p.group, size: 200)),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
          child: Text(keepUnits(p.name), textAlign: TextAlign.center, style: context.txt.headlineSmall),
        ),
        if (p.brand.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
            child: Text(p.brand,
                textAlign: TextAlign.center, style: context.txt.bodyLarge?.copyWith(color: context.boje.muted)),
          ),
        const SizedBox(height: 24),
        if (mine.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text('Nema ga u tvojim radnjama.', textAlign: TextAlign.center, style: context.txt.titleMedium),
          )
        else
          _Best(p, mine, km: _km(mine.first), online: online[mine.first.chain.id]),
        if (mine.isNotEmpty) ...[
          const SizedBox(height: 16),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: side),
            title: Text('Radnje na mapi', style: context.txt.titleSmall?.copyWith(color: context.cs.primary)),
            trailing: Icon(Icons.map_outlined, color: context.cs.primary),
            onTap: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => MapScreen(productId: p.id, title: p.name))),
          ),
        ],
        if (mine.length > 1) ...[
          const Divider(indent: side, endIndent: side),
          for (final (i, c) in mine.skip(1).indexed) ...[
            if (i > 0) const RowLine(indent: side + 40 + 12),
            _ChainRow(c, km: _km(c), online: online[c.chain.id], than: mine.first.best.effective),
          ],
        ],
        if (others.isNotEmpty) ...[
          const Divider(indent: side, endIndent: side),
          if (mine.isNotEmpty)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: side),
              title: Text('Ima ga i u još ${plural(others.length, 'lancu', 'lanca', 'lanaca')}', style: context.txt.titleSmall),
              subtitle: Text('od ${fmtPrice(others.first.best.effective)}', style: context.txt.bodySmall),
              trailing: Icon(open ? Icons.expand_less : Icons.expand_more),
              onTap: () => setState(() => _showOthers = !_showOthers),
            ),
          if (open)
            for (final (i, c) in others.indexed) ...[
              if (i > 0) const RowLine(indent: side + 40 + 12),
              _ChainRow(c, km: _km(c), online: online[c.chain.id]),
            ],
        ],
        if (p.hasBarcode)
          Padding(
            padding: const EdgeInsets.fromLTRB(side, 24, side, 0),
            child: Text('Barkod ${p.ean}', style: context.txt.bodySmall),
          ),
      ]),
    );
  }
}

/// najbliža radnja svakog lanca
Map<int, double> nearestByChain(List<Store> stores, LatLng pos) {
  final out = <int, double>{};
  for (final s in stores) {
    final d = Locator.km(pos, s.lat, s.lon);
    if (d < (out[s.chainId] ?? double.infinity)) out[s.chainId] = d;
  }
  return out;
}

/// najbliža radnja za svaki cenovnik
Map<int, double> nearestByFormat(List<Store> stores, LatLng pos) {
  final out = <int, double>{};
  for (final s in stores) {
    if (s.formatId == null) continue;
    final d = Locator.km(pos, s.lat, s.lon);
    if (d < (out[s.formatId!] ?? double.infinity)) out[s.formatId!] = d;
  }
  return out;
}

/// dodatni redovi uz ponudu: vrsta radnje, kraj akcije, stariji cenovnik, niža cena na sajtu lanca
List<String> _notes(ChainOffer c, Offer? online) {
  final o = c.best;
  final built = app.store.builtAt;
  final d = o.date;
  final age = built == null || d == null
      ? 0
      : DateTime(built.year, built.month, built.day).difference(DateTime(d ~/ 10000, (d ~/ 100) % 100, d % 100)).inDays;
  return [
    ?c.formatNote,
    if (o.onSale && o.saleTo != null) 'Akcija do ${fmtDateInt(o.saleTo)}',
    if (age > 3) 'Cena od ${fmtDateInt(d)}',
    if (online != null && o.effective - online.effective >= 0.01) '${online.formatName}: ${fmtPrice(online.effective)}',
  ];
}

/// Najbolja cena: etiketa, lanac i koliko se štedi.
class _Best extends StatelessWidget {
  final ProductHit p;
  final List<ChainOffer> mine;
  final double? km;
  final Offer? online;
  const _Best(this.p, this.mine, {this.km, this.online});

  @override
  Widget build(BuildContext context) {
    final c = mine.first, o = c.best;
    final saving = mine.length > 1 ? mine.last.best.effective - o.effective : 0.0;
    final per = perUnit(p.name, o.effective);
    final muted = context.txt.bodyMedium?.copyWith(color: context.boje.muted);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(children: [
        Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 4, children: [
          PriceTag(o.effective, size: 34),
          if (o.onSale) Text(fmtPrice(o.price), style: muted?.copyWith(decoration: TextDecoration.lineThrough)),
        ]),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          ChainLogo(c.chain, size: 32),
          const SizedBox(width: 10),
          Flexible(child: Text(km == null ? c.chain.name : '${c.chain.name}, ${fmtKm(km!)}', style: context.txt.titleMedium)),
        ]),
        const SizedBox(height: 8),
        if (saving >= 0.01)
          Text('${fmtPrice(saving)} manje nego u radnji ${mine.last.chain.name}',
              textAlign: TextAlign.center, style: context.txt.bodyLarge)
        else if (mine.length > 1)
          Text('Ista cena u svim tvojim radnjama', textAlign: TextAlign.center, style: context.txt.bodyLarge),
        for (final n in [?per, ..._notes(c, online)])
          Padding(padding: const EdgeInsets.only(top: 2), child: Text(n, textAlign: TextAlign.center, style: muted)),
      ]),
    );
  }
}

class _ChainRow extends StatelessWidget {
  final ChainOffer c;
  final double? km;
  final double? than; // najbolja cena, za razliku
  final Offer? online;
  const _ChainRow(this.c, {this.km, this.than, this.online});

  @override
  Widget build(BuildContext context) {
    final diff = than == null ? 0.0 : c.best.effective - than!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: side, vertical: 10),
      child: Row(children: [
        ChainLogo(c.chain, size: 40),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(km == null ? c.chain.name : '${c.chain.name}, ${fmtKm(km!)}', style: context.txt.bodyLarge),
            for (final n in _notes(c, online)) Text(n, style: context.txt.bodySmall),
          ]),
        ),
        const SizedBox(width: 12),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          PriceText(c.best),
          if (diff >= 0.01) Text('+${fmtPrice(diff)}', style: context.txt.bodySmall),
        ]),
      ]),
    );
  }
}

/// Dugme pri dnu: dodavanje na spisak, posle toga količina.
class _AddBar extends StatelessWidget {
  final ProductHit p;
  const _AddBar(this.p);

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
            color: context.cs.surface, border: Border(top: BorderSide(color: context.boje.line))),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: side, vertical: 10),
            child: ListenableBuilder(
              listenable: app.list,
              builder: (context, _) {
                final it = app.list.items.where((i) => i.ean == p.ean).firstOrNull;
                if (it == null) {
                  return SizedBox(
                    width: double.infinity,
                    child: FilledButton(onPressed: () => app.list.add(p.ean, p.name), child: const Text('Dodaj na spisak')),
                  );
                }
                return SizedBox(
                  height: 52,
                  child: Row(children: [
                    Expanded(child: Text('Na spisku', style: context.txt.titleMedium)),
                    QtyStepper(qty: it.qty, onChanged: (n) => app.list.setQty(it, n)),
                  ]),
                );
              },
            ),
          ),
        ),
      );
}
