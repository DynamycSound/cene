import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/models.dart';
import '../data/web_shops.dart';
import 'theme.dart';
import 'widgets.dart';

/// Tehnika: isti (ili najsličniji) proizvod u ostalim izabranim web prodavnicama.
class WebProductScreen extends StatefulWidget {
  final WebProduct product;
  const WebProductScreen({super.key, required this.product});
  @override
  State<WebProductScreen> createState() => _WebProductScreenState();
}

class _WebProductScreenState extends State<WebProductScreen> {
  List<WebProduct> _others = [];
  List<WebShopError> _errors = [];
  bool _loading = true;

  Set<String> get _shops => {
        for (final s in ['gigatron', 'uspon'])
          if (s != widget.product.shop && app.settings.isSelected(s)) s,
      };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final p = widget.product;
    final (res, errs) = await searchWeb(compareQuery(p.name), _shops);
    final m = res.where((r) => nameSimilarity(r.name, p.name) >= 0.6 || (p.ean != null && r.ean == p.ean)).toList()
      ..sort((a, b) => (a.price ?? double.infinity).compareTo(b.price ?? double.infinity));
    if (!mounted) return;
    setState(() {
      _others = m;
      _errors = errs;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final db = app.store.db!;
    final p = widget.product;
    final chain = db.chainBySlug(p.shop);
    final name = chain?.name ?? p.shop;
    final tehno = db.chainBySlug('tehnomanija');
    final cheapest = _others.every((o) => (o.price ?? double.infinity) >= (p.price ?? double.infinity));
    return Scaffold(
      appBar: AppBar(),
      bottomNavigationBar: DecoratedBox(
        decoration:
            BoxDecoration(color: context.cs.surface, border: Border(top: BorderSide(color: context.boje.line))),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: side, vertical: 10),
            child: FilledButton(onPressed: () => openUrl(context, p.url), child: Text('Otvori na sajtu $name')),
          ),
        ),
      ),
      body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        Center(child: ProductImage(url: p.image, size: 200)),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Text(p.name, textAlign: TextAlign.center, style: context.txt.titleLarge),
        ),
        Center(
          child: cheapest && p.price != null
              ? PriceTag(p.price!, size: 32)
              : Text(fmtPrice(p.price), style: context.txt.headlineSmall),
        ),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          ChainLogo(chain, size: 32),
          const SizedBox(width: 10),
          Text(p.available ? name : '$name, nema na stanju', style: context.txt.titleMedium),
        ]),
        const SizedBox(height: 16),
        if (_loading)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
        else ...[
          for (final e in _errors.where((e) => e.blocked))
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: side),
              title: Text('Otvori na sajtu ${db.chainBySlug(e.shop)?.name ?? e.shop}',
                  style: context.txt.titleSmall?.copyWith(color: context.cs.primary)),
              trailing: Icon(Icons.open_in_new, size: 20, color: context.cs.primary),
              onTap: () => openUrl(context, shopSearchUrl(e.shop, compareQuery(p.name))),
            ),
          for (final e in _errors.where((e) => !e.blocked))
            ErrorLine('${db.chainBySlug(e.shop)?.name ?? e.shop} trenutno ne odgovara.', retry: _load),
          if (_others.isEmpty && _errors.isEmpty && _shops.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Text('Isti model nije nađen na sajtu ${_shops.map((s) => db.chainBySlug(s)?.name ?? s).join(' i ')}.',
                  textAlign: TextAlign.center, style: context.txt.bodyMedium?.copyWith(color: context.boje.muted)),
            ),
          if (_others.isNotEmpty) const SectionTitle('Slično na drugim sajtovima'),
          for (final (i, m) in _others.indexed) ...[
            if (i > 0) const RowLine(indent: side + 40 + 12),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: side, vertical: 4),
              leading: ChainLogo(db.chainBySlug(m.shop), size: 40),
              title: Text(m.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.txt.bodyLarge),
              subtitle: m.available ? null : const Text('nema na stanju'),
              trailing: Text(fmtPrice(m.price), style: context.txt.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              onTap: () => openUrl(context, m.url),
            ),
          ],
        ],
        if (tehno?.searchUrl != null && app.settings.isSelected('tehnomanija'))
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: side),
            title: Text('Otvori na sajtu Tehnomanija', style: context.txt.titleSmall?.copyWith(color: context.cs.primary)),
            trailing: Icon(Icons.open_in_new, size: 20, color: context.cs.primary),
            onTap: () =>
                openUrl(context, tehno!.searchUrl!.replaceAll('{q}', Uri.encodeComponent(compareQuery(p.name)))),
          ),
      ]),
    );
  }
}
