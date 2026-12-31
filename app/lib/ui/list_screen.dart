import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/db.dart';
import '../data/location.dart';
import '../data/models.dart';
import '../data/shopping_list.dart';
import '../main.dart';
import 'map_screen.dart';
import 'search_screen.dart';
import 'theme.dart';
import 'widgets.dart';

/// Spisak za kupovinu kao plan: u kojoj radnji se šta kupuje i koliko sve zajedno košta.
class ListScreen extends StatefulWidget {
  const ListScreen({super.key});
  @override
  State<ListScreen> createState() => _ListScreenState();
}

class _ListScreenState extends State<ListScreen> with TabScreen {
  @override
  int get tab => 1;
  @override
  void refresh() => _compute();

  TripPlan? _plan;
  Map<ListItem, ProductHit> _products = {};
  Map<ListItem, Offer> _elsewhere = {}; // najniža cena van izabranih radnji
  Map<int, double> _km = const {}, _formatKm = const {};
  int _seq = 0;
  PriceDb? _db;

  @override
  void initState() {
    super.initState();
    app.list.addListener(_compute);
    app.settings.addListener(changed);
    app.store.addListener(_newPrices);
    _compute();
  }

  @override
  void dispose() {
    app.list.removeListener(_compute);
    app.settings.removeListener(changed);
    app.store.removeListener(_newPrices);
    super.dispose();
  }

  /// napredak preuzimanja javlja promenu stotinu puta, a spisak zavisi samo od baze
  void _newPrices() {
    if (app.store.db != _db) changed();
  }

  double? _kmOf(Offer o) => _formatKm[o.formatId] ?? _km[o.chain.id];

  Future<void> _compute() async {
    final db = _db = app.store.db;
    if (db == null) return;
    if (mounted) setState(() {}); // količina i kvačica se vide odmah, zbir stiže za trenutak
    final seq = ++_seq;
    final sel = app.settings.selectedFormatIds(db);
    final usable = db.usableFormats(Locator.last);
    final items = List.of(app.list.items);
    final byItem = <ListItem, ProductHit>{};
    for (final it in items) {
      if (await db.resolve(it.ean, it.name, sel) case final p?) byItem[it] = p;
    }
    if (seq != _seq) return;
    // stavka dodata sa starijom bazom dobija današnji (očišćen) naziv; rename javlja promenu i računa se ponovo
    await app.list.rename({for (final e in byItem.entries) e.key: e.value.name});
    if (seq != _seq) return;
    final all = await db.offersFor(byItem.values.map((p) => p.id));
    if (!mounted || seq != _seq) return;
    final (km, formatKm) = db.nearest(Locator.last);
    _km = km;
    _formatKm = formatKm;
    List<Offer> of(ListItem it, bool Function(int) ok) =>
        [...(all[byItem[it]?.id] ?? const <Offer>[]).where((o) => ok(o.formatId))];
    final plan = planTrips(items, {for (final it in items) it: of(it, sel.contains)}, km: (o) => _kmOf(o) ?? 0);
    setState(() {
      _plan = plan;
      _products = byItem;
      _elsewhere = {for (final it in items) it: ?of(it, usable.contains).firstOrNull};
    });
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
    final items = app.list.items;
    final plan = _plan;
    final trip = plan?.pick(app.settings.stops);
    // stavka dodata ili izbačena pre nego što stigne nov plan
    final shown = {for (final s in trip?.stops ?? const <TripStop>[]) for (final l in s.lines) l.$1};
    final missing = [for (final it in items) if (!shown.contains(it)) it];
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
              text: 'Dodaj šta ti treba i videćeš šta da kupiš u kojoj radnji da sve zajedno izađe najmanje.',
              action: FilledButton(onPressed: () => currentTab.value = 0, child: const Text('Nađi proizvod')))
          : plan == null
              ? const SizedBox.shrink() // prvi račun traje tren; vrteška bi samo zatreperila
              : ListView(padding: const EdgeInsets.only(bottom: 32), children: [
                  if (trip != null) ...[
                    if (plan.trips.length > 1) _Choices(plan.trips, trip),
                    _summary(context, plan, trip),
                    for (final s in trip.stops) ..._stop(context, s, items),
                  ],
                  if (missing.isNotEmpty) ...[
                    SectionTitle(trip == null ? 'Ničega nema u tvojim radnjama' : 'Ovoga nema u tvojim radnjama'),
                    for (final (i, it) in missing.indexed) ...[
                      if (i > 0) const RowLine(indent: 56),
                      _item(context, it, null),
                    ],
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                      child: Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(onPressed: () => currentTab.value = 3, child: const Text('Izaberi još radnji'))),
                    ),
                  ],
                  if (trip != null) ..._others(context, plan, trip),
                ]),
    );
  }

  Widget _summary(BuildContext context, TripPlan plan, Trip trip) {
    final one = plan.trips.first;
    final saving = one.total - trip.total;
    final muted = context.txt.bodyMedium?.copyWith(color: context.boje.muted);
    return Padding(
      padding: const EdgeInsets.fromLTRB(side, 16, side, 0),
      child: Wrap(spacing: 14, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        PriceTag(trip.total, size: 28),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text([for (final s in trip.stops) s.chain.name].join(' + '), style: context.txt.titleMedium),
          if (saving >= 1 && one.stops.length == 1) Text('${fmtPrice(saving)} manje nego u jednoj radnji', style: muted),
        ]),
      ]),
    );
  }

  Iterable<Widget> _stop(BuildContext context, TripStop s, List<ListItem> items) sync* {
    final km = _kmOf(s.lines.first.$2);
    final sub = [
      if (km != null) fmtKm(km),
      if (s.formatName != null && s.formatName != s.chain.name) 'cene za ${s.formatName}',
    ].join(', ');
    yield InkWell(
      onTap: () => Navigator.push(
          context, MaterialPageRoute(builder: (_) => MapScreen(onlyChainId: s.chain.id, title: s.chain.name))),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(side, 24, side, 8),
        child: Row(children: [
          ChainLogo(s.chain, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.chain.name, style: context.txt.titleLarge),
              if (sub.isNotEmpty) Text(sub, style: context.txt.bodySmall),
            ]),
          ),
          Icon(Icons.map_outlined, semanticLabel: 'Na mapi', color: context.cs.primary),
          const SizedBox(width: 16),
          Text(fmtPrice(s.total), style: context.txt.titleLarge),
        ]),
      ),
    );
    final lines = [for (final l in s.lines) if (items.contains(l.$1)) l];
    for (final (i, (it, o)) in lines.indexed) {
      if (i > 0) yield const RowLine(indent: 56);
      yield _item(context, it, o);
    }
  }

  Widget _item(BuildContext context, ListItem it, Offer? o) {
    final p = _products[it];
    final other = _elsewhere[it];
    final small = context.txt.bodySmall;
    return Dismissible(
      key: ObjectKey(it),
      background: ColoredBox(color: context.boje.soft),
      onDismissed: (_) => _remove(it),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, side, 4),
        child: Row(children: [
          Checkbox(value: it.done, onChanged: (v) => app.list.setDone(it, v ?? false)),
          Expanded(
            child: InkWell(
              onTap: p == null ? null : () => openProduct(context, p.id),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(keepUnits(it.name),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.txt.bodyLarge?.copyWith(
                          color: it.done ? context.boje.muted : null,
                          decoration: it.done ? TextDecoration.lineThrough : null)),
                  if (o != null && it.qty > 1)
                    Text('${it.qty} × ${fmtPrice(o.effective)}', style: small)
                  else if (o == null && other != null)
                    Text('${other.chain.name} ga ima za ${fmtPrice(other.effective)}', style: small),
                ]),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
            if (o != null) Text(fmtPrice(o.effective * it.qty), style: context.txt.titleMedium),
            if (!it.done) QtyStepper(qty: it.qty, onChanged: (n) => n == 0 ? _remove(it) : app.list.setQty(it, n), small: true),
          ]),
        ]),
      ),
    );
  }

  /// samo radnje koje imaju ceo spisak: iznos bez hleba nije cena spiska
  Iterable<Widget> _others(BuildContext context, TripPlan plan, Trip trip) sync* {
    final others = [
      for (final t in plan.single)
        if (trip.stops.length > 1 || t.stops.first.chain != trip.stops.first.chain) t,
    ];
    if (others.isEmpty) return;
    yield const SectionTitle('Ceo spisak na jednom mestu');
    for (final (i, t) in others.take(5).indexed) {
      final s = t.stops.first;
      final km = _kmOf(s.lines.first.$2);
      if (i > 0) yield const RowLine(indent: side + 36 + 12);
      yield Padding(
        padding: const EdgeInsets.symmetric(horizontal: side, vertical: 10),
        child: Row(children: [
          ChainLogo(s.chain, size: 36),
          const SizedBox(width: 12),
          Expanded(child: Text(km == null ? s.chain.name : '${s.chain.name}, ${fmtKm(km)}', style: context.txt.bodyLarge)),
          const SizedBox(width: 12),
          Text(fmtPrice(t.total), style: context.txt.titleMedium),
        ]),
      );
    }
  }
}

/// Koliko radnji da se obiđe; ispod svake mogućnosti piše koliko tada sve košta.
class _Choices extends StatelessWidget {
  final List<Trip> trips;
  final Trip picked;
  const _Choices(this.trips, this.picked);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(side, 4, side, 0),
        child: Row(children: [
          for (final (i, t) in trips.indexed) ...[
            if (i > 0) gapS,
            Expanded(
              child: Semantics(
                selected: t == picked,
                button: true,
                child: Material(
                  color: t == picked ? context.cs.secondaryContainer : context.boje.soft,
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => app.settings.setStops(t.stops.length),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                      child: Column(children: [
                        Text(plural(t.stops.length, 'radnja', 'radnje', 'radnji'),
                            style: context.txt.bodySmall
                                ?.copyWith(color: t == picked ? context.cs.primary : null, fontWeight: FontWeight.w600)),
                        FittedBox(fit: BoxFit.scaleDown, child: Text(fmtPrice(t.total), style: context.txt.titleMedium)),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ]),
      );
}
