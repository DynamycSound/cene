import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/models.dart';
import '../data/shopping_list.dart';
import '../main.dart';
import 'map_screen.dart';
import 'search_screen.dart';
import 'theme.dart';
import 'widgets.dart';

/// Spisak za kupovinu i odgovor na pitanje gde ga kupiti.
class ListScreen extends StatefulWidget {
  const ListScreen({super.key});
  @override
  State<ListScreen> createState() => _ListScreenState();
}

class _ListScreenState extends State<ListScreen> {
  BasketResult? _r;
  Map<ListItem, ProductHit> _products = {};
  Map<ListItem, Offer> _best = {};
  bool _showSplit = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    app.list.addListener(_compute);
    app.settings.addListener(_compute);
    app.store.addListener(_compute);
    _compute();
  }

  @override
  void dispose() {
    app.list.removeListener(_compute);
    app.settings.removeListener(_compute);
    app.store.removeListener(_compute);
    super.dispose();
  }

  Future<void> _compute() async {
    final db = app.store.db;
    if (db == null) return;
    if (mounted) setState(() {}); // količina i kvačica se vide odmah, zbir stiže za trenutak
    final seq = ++_seq;
    final sel = app.settings.selectedFormatIds(db);
    final items = List.of(app.list.items);
    final byItem = <ListItem, ProductHit>{};
    for (final it in items) {
      final ps = await db.byEan(it.ean, sel);
      if (ps.isEmpty) continue;
      // isti barkod može da nosi više proizvoda (komad i kutija): isti naziv, inače onaj koji drži najviše lanaca
      final same = ps.where((p) => p.name == it.name).toList();
      byItem[it] = (same.isEmpty ? ps : same).reduce((a, b) => b.nChains > a.nChains ? b : a);
    }
    if (seq != _seq) return;
    // stavka dodata sa starijom bazom dobija današnji (očišćen) naziv; rename javlja promenu i računa se ponovo
    await app.list.rename({for (final e in byItem.entries) e.key: e.value.name});
    if (seq != _seq) return;
    final all = await db.offersFor(byItem.values.map((p) => p.id));
    final offers = {
      for (final it in items)
        it: [...(all[byItem[it]?.id] ?? <Offer>[]).where((o) => sel.contains(o.formatId))],
    };
    final r = planBasket(items, offers);
    if (mounted && seq == _seq) {
      setState(() {
        _r = r;
        _products = byItem;
        _best = {for (final e in offers.entries) if (e.value.isNotEmpty) e.key: e.value.first};
      });
    }
  }

  void _undo(String text, List<ListItem> before) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
          content: Text(text), action: SnackBarAction(label: 'Vrati', onPressed: () => app.list.restoreAll(before))));
  }

  Future<void> _remove(ListItem it) async {
    final before = List.of(app.list.items);
    await app.list.setQty(it, 0);
    if (mounted) _undo('Izbačeno: ${it.name}', before);
  }

  Future<void> _clear({required bool onlyDone}) async {
    final before = List.of(app.list.items);
    if (onlyDone) {
      await app.list.restoreAll(before.where((i) => !i.done).toList());
    } else {
      await app.list.clear();
    }
    if (mounted) _undo(onlyDone ? 'Izbačeno što je kupljeno' : 'Spisak je ispražnjen', before);
  }

  @override
  Widget build(BuildContext context) {
    final items = [...app.list.items.where((i) => !i.done), ...app.list.items.where((i) => i.done)];
    final r = _r;
    return Scaffold(
      appBar: AppBar(title: const Text('Spisak'), actions: [
        if (items.isNotEmpty)
          PopupMenuButton<bool>(
            tooltip: 'Još',
            onSelected: (done) => _clear(onlyDone: done),
            itemBuilder: (_) => [
              if (items.any((i) => i.done)) const PopupMenuItem(value: true, child: Text('Izbaci kupljeno')),
              const PopupMenuItem(value: false, child: Text('Isprazni spisak')),
            ],
          ),
      ]),
      body: items.isEmpty
          ? EmptyHint(
              picture: 'voce',
              title: 'Spisak je prazan',
              text: 'Dodaj šta ti treba i videćeš u kojoj radnji ceo račun izađe najmanje.',
              action: FilledButton(onPressed: () => currentTab.value = 0, child: const Text('Nađi proizvod')))
          : ListView(padding: const EdgeInsets.only(bottom: 32), children: [
              for (final (i, it) in items.indexed) ...[
                if (i > 0) const RowLine(indent: 56),
                _item(context, it),
              ],
              if (r != null) ..._plan(context, r),
            ]),
    );
  }

  Widget _item(BuildContext context, ListItem it) {
    final o = _best[it];
    final p = _products[it];
    return Dismissible(
      key: ObjectKey(it),
      background: ColoredBox(color: context.boje.soft),
      onDismissed: (_) => _remove(it),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
        child: Row(children: [
          Checkbox(value: it.done, onChanged: (v) => app.list.setDone(it, v ?? false)),
          Expanded(
            child: InkWell(
              onTap: p == null ? null : () => openProduct(context, p.id),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(keepUnits(it.name),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.txt.bodyLarge?.copyWith(
                          color: it.done ? context.boje.muted : null,
                          decoration: it.done ? TextDecoration.lineThrough : null)),
                  if (!it.done)
                    Text(
                        o == null
                            ? (_r == null ? '' : 'Nema ga u tvojim radnjama')
                            : 'od ${fmtPrice(o.effective)}, ${o.chain.name}',
                        style: context.txt.bodySmall),
                ]),
              ),
            ),
          ),
          if (!it.done) QtyStepper(qty: it.qty, onChanged: (n) => n == 0 ? _remove(it) : app.list.setQty(it, n)),
        ]),
      ),
    );
  }

  List<Widget> _plan(BuildContext context, BasketResult r) {
    final b = r.bestSingle;
    if (b == null) {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(side, 24, side, 16),
          child: Text('Ništa sa spiska nije nađeno u tvojim radnjama.', style: context.txt.bodyLarge),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: side),
          child: FilledButton(onPressed: () => currentTab.value = 3, child: const Text('Izaberi još radnji')),
        ),
      ];
    }
    final muted = context.txt.bodyMedium?.copyWith(color: context.boje.muted);
    final here = r.split.length - (b.missing.length - r.nowhere.length); // stavke koje ova radnja ima
    final saving = b.missing.length == r.nowhere.length ? b.total - r.splitTotal : 0.0;
    final chains = <Chain, List<SplitLine>>{};
    for (final l in r.split) {
      chains.putIfAbsent(l.offer.chain, () => []).add(l);
    }
    // precizno: fali samo ono što druga tvoja radnja ima
    final missing = b.missing.where((m) => !r.nowhere.contains(m)).toList();
    return [
      const SectionTitle('Kupi ovde'),
      Padding(
        padding: const EdgeInsets.fromLTRB(side, 4, side, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 14, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
            PriceTag(b.total, size: 28),
            Row(mainAxisSize: MainAxisSize.min, children: [
              ChainLogo(b.chain, size: 36),
              const SizedBox(width: 10),
              Flexible(child: Text(b.label, style: context.txt.titleLarge)),
            ]),
          ]),
          gapS,
          Text(
              missing.isEmpty
                  ? (app.list.items.length == 1 || r.nowhere.isNotEmpty ? '$here od ${app.list.items.length} sa spiska' : 'Ima sve sa spiska')
                  : 'Nema: ${missing.join(', ')}',
              style: context.txt.bodyLarge),
          if (b.formatName != null) Text('Cene iz radnji „${b.formatName}“', style: muted),
        ]),
      ),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: side),
        title: Text('Najbliža ${b.label} na mapi', style: context.txt.titleSmall?.copyWith(color: context.cs.primary)),
        trailing: Icon(Icons.map_outlined, color: context.cs.primary),
        onTap: () => Navigator.push(
            context, MaterialPageRoute(builder: (_) => MapScreen(onlyChainId: b.chain.id, title: b.label))),
      ),
      if (chains.length > 1) ...[
        const Divider(indent: side, endIndent: side),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: side),
          title: Text(saving > 0.5
              ? 'Uštedi još ${fmtPrice(saving)} ako obiđeš ${plural(chains.length, 'radnju', 'radnje', 'radnji')}'
              : 'Sve po najnižoj ceni u ${plural(chains.length, 'radnji', 'radnje', 'radnji')}'),
          subtitle: Text('ukupno ${fmtPrice(r.splitTotal)}', style: muted),
          trailing: Icon(_showSplit ? Icons.expand_less : Icons.expand_more),
          onTap: () => setState(() => _showSplit = !_showSplit),
        ),
        if (_showSplit)
          for (final e in chains.entries)
            Padding(
              padding: const EdgeInsets.fromLTRB(side, 8, side, 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ChainLogo(e.key, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(e.key.name, style: context.txt.titleMedium),
                    for (final l in e.value)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(child: Text('${l.qty > 1 ? '${l.qty} × ' : ''}${keepUnits(l.item)}')),
                          const SizedBox(width: 12),
                          Text(fmtPrice(l.offer.effective * l.qty)),
                        ]),
                      ),
                  ]),
                ),
              ]),
            ),
      ],
      if (r.stores.length > 1) ...[
        const SectionTitle('U drugim radnjama'),
        for (final (i, s) in r.stores.skip(1).indexed) ...[
          if (i > 0) const RowLine(indent: side + 36 + 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: side, vertical: 10),
            child: Row(children: [
              ChainLogo(s.chain, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.label, style: context.txt.bodyLarge),
                  if (s.missing.isNotEmpty)
                    Text('Nema: ${s.missing.join(', ')}', maxLines: 2, overflow: TextOverflow.ellipsis, style: context.txt.bodySmall),
                ]),
              ),
              const SizedBox(width: 12),
              Text(fmtPrice(s.total), style: context.txt.titleMedium),
            ]),
          ),
        ],
      ],
    ];
  }
}
