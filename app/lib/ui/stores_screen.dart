import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/db.dart';
import '../data/location.dart';
import '../data/models.dart';
import '../data/settings.dart';
import '../util/fold.dart';
import 'theme.dart';
import 'widgets.dart';

/// Lanci u kojima korisnik kupuje. Sa [onDone] je to drugi korak prvog pokretanja.
class StoresScreen extends StatefulWidget {
  final VoidCallback? onDone;
  const StoresScreen({super.key, this.onDone});
  @override
  State<StoresScreen> createState() => _StoresScreenState();
}

class _StoresScreenState extends State<StoresScreen> {
  static const _nearKm = 15.0;

  final _filter = TextEditingController();
  Map<int, int> _storeCounts = {};
  PriceDb? _db;
  bool _allRest = false; // „Ostali lanci“ su sklopljeni dok se ne zatraže
  String? _problem;
  Future<bool> Function()? _fix;
  bool _locating = false;

  @override
  void initState() {
    super.initState();
    _filter.addListener(() => setState(() {}));
    app.store.addListener(_load);
    app.settings.addListener(_changed);
    _load();
    _locate(ask: false);
  }

  @override
  void dispose() {
    app.store.removeListener(_load);
    app.settings.removeListener(_changed);
    _filter.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  /// km do najbliže radnje svakog lanca, za mesto koje se sada zna
  Map<int, double> get _km => app.store.db!.nearest(Locator.last).$1;

  void _load() {
    final db = app.store.db;
    if (db == null || db == _db) return; // napredak preuzimanja javlja promenu stotinu puta
    _db = db;
    final n = <int, int>{};
    for (final p in db.places) {
      n[p.chainId] = (n[p.chainId] ?? 0) + 1;
    }
    setState(() => _storeCounts = n);
  }

  Future<void> _locate({required bool ask}) async {
    setState(() => _locating = ask);
    final r = await app.locate(ask: ask);
    if (!mounted) return;
    setState(() {
      _locating = false;
      _problem = ask && r.pos == null ? r.problem : null;
      _fix = r.fix;
    });
  }

  @override
  Widget build(BuildContext context) {
    final db = app.store.db!;
    final f = fold(_filter.text.trim());
    final all = db.chains.values.where((c) => f.isEmpty || fold(c.name).contains(f)).toList();
    final gov = all.where((c) => c.isGov).toList()
      ..sort((a, b) => (_storeCounts[b.id] ?? 0).compareTo(_storeCounts[a.id] ?? 0));
    final near = gov.where((c) => (_km[c.id] ?? 1e9) <= _nearKm).toList()..sort((a, b) => _km[a.id]!.compareTo(_km[b.id]!));
    final rest = gov.where((c) => !near.contains(c)).toList();
    final tech = all.where((c) => !c.isGov).toList();
    // uz radnje u blizini daleke niko ne traži; bez lokacije se vidi dvanaest najvećih
    final few = f.isNotEmpty || _allRest
        ? rest
        : [for (final (i, c) in rest.indexed) if (app.settings.isSelected(c.slug) || near.isEmpty && i < 12) c];
    final first = widget.onDone != null;
    return Scaffold(
      appBar: AppBar(title: Text(first ? 'Gde kupuješ?' : 'Radnje')),
      bottomNavigationBar: !first
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(side, 8, side, 12),
                child: ListenableBuilder(
                  listenable: app.settings,
                  builder: (context, _) => FilledButton(
                    onPressed: app.settings.selected.isEmpty ? null : widget.onDone,
                    child: Text(app.settings.selected.isEmpty ? 'Izaberi bar jednu' : 'Prikaži cene'),
                  ),
                ),
              ),
            ),
      body: ListenableBuilder(
        listenable: app.settings,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.only(bottom: 24),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(side, 4, side, 8),
              child: TextField(
                controller: _filter,
                autocorrect: false,
                decoration: InputDecoration(
                  hintText: 'Nađi lanac',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _filter.text.isEmpty
                      ? null
                      : IconButton(tooltip: 'Obriši', icon: const Icon(Icons.close), onPressed: _filter.clear),
                ),
              ),
            ),
            if (_km.isEmpty && f.isEmpty)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: side),
                title: Text('Prvo pokaži radnje blizu mene', style: context.txt.titleSmall?.copyWith(color: context.cs.primary)),
                trailing: _locating
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(Icons.near_me_outlined, size: 22, color: context.cs.primary),
                onTap: _locating ? null : () => _locate(ask: true),
              ),
            if (_problem != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(side, 0, 4, 8),
                child: Row(children: [
                  Expanded(child: Text(_problem!, style: context.txt.bodyMedium?.copyWith(color: context.cs.error))),
                  if (_fix != null) TextButton(onPressed: _fix, child: const Text('Podesi')),
                ]),
              ),
            if (near.isNotEmpty) const SectionTitle('Blizu tebe'),
            ..._rows(context, near),
            if (few.isNotEmpty && near.isNotEmpty) const SectionTitle('Ostali lanci'),
            ..._rows(context, few),
            if (few.length < rest.length)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: side),
                title: Text('Prikaži još ${plural(rest.length - few.length, 'lanac', 'lanca', 'lanaca')}',
                    style: context.txt.titleSmall?.copyWith(color: context.cs.primary)),
                subtitle: near.isEmpty ? null : Text('Nemaju radnju do ${_nearKm.round()} km', style: context.txt.bodySmall),
                trailing: Icon(Icons.expand_more, color: context.cs.primary),
                onTap: () => setState(() => _allRest = true),
              ),
            if (tech.isNotEmpty) const SectionTitle('Tehnika'),
            ..._rows(context, tech),
            if (all.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 48, 32, 0),
                child: Text('Nema lanca „${_filter.text.trim()}“.\nU aplikaciji su samo lanci koji objavljuju cenovnik.',
                    textAlign: TextAlign.center, style: context.txt.bodyLarge),
              ),
          ],
        ),
      ),
    );
  }

  Iterable<Widget> _rows(BuildContext context, List<Chain> chains) sync* {
    final db = app.store.db!;
    final used = {for (final f in app.settings.selectedFormatIds(db)) db.formats[f]!.chainId};
    final far = db.farChains(Locator.last).difference(used);
    for (final (i, c) in chains.indexed) {
      if (i > 0) yield const RowLine(indent: side + 40 + 12);
      final on = app.settings.isSelected(c.slug);
      void toggle() => app.settings.setSelected([AppSettings.key(c.slug)], !on);
      final km = _km[c.id];
      final sub = c.kind == 'link'
          ? 'Samo link ka sajtu'
          : !c.isGov
              ? 'Cene sa sajta'
              : km == null
                  ? null
                  : km <= _nearKm
                      ? fmtKm(km)
                      : on && far.contains(c.id)
                          ? 'Najbliža na ${fmtKm(km)}, zato se ne računa'
                          : 'Najbliža na ${fmtKm(km)}';
      yield InkWell(
        onTap: toggle,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(side, 8, 4, 8),
          child: Row(children: [
            ChainLogo(c, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(c.name, style: context.txt.bodyLarge),
                if (sub != null) Text(sub, style: context.txt.bodySmall),
              ]),
            ),
            Checkbox(value: on, onChanged: (_) => toggle()),
          ]),
        ),
      );
    }
  }
}
