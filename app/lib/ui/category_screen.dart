import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/categories.dart';
import '../data/models.dart';
import '../main.dart';
import 'search_screen.dart';
import 'theme.dart';
import 'widgets.dart';

/// Proizvodi jedne grupe u izabranim radnjama: omiljeni, pa oni koji se najviše kupuju.
class CategoryScreen extends StatefulWidget {
  final CategoryGroup group;
  const CategoryScreen({super.key, required this.group});
  @override
  State<CategoryScreen> createState() => _CategoryScreenState();
}

class _CategoryScreenState extends State<CategoryScreen> {
  late String? _part = widget.group.start; // null = sve
  List<ProductHit>? _hits;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = app.store.db!;
    final seq = ++_seq;
    final names = _part == null ? widget.group.categories : [widget.group.parts[_part]!];
    final h = await db.byCategory(names, app.settings.selectedFormatIds(db), fav: app.settings.favorites.keys.toSet());
    if (mounted && seq == _seq) setState(() => _hits = h);
  }

  void _pick(String? p) {
    setState(() {
      _part = p;
      _hits = null;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.group;
    final hits = _hits;
    return Scaffold(
      appBar: AppBar(title: Text(g.name)),
      body: Column(children: [
        if (g.parts.length > 1)
          SizedBox(
            height: 48 * MediaQuery.textScalerOf(context).scale(1).clamp(1, 1.4),
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: side),
              children: [
                for (final p in [null, ...g.parts.keys])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Center(
                      child: ChoiceChip(label: Text(p ?? 'Sve'), selected: p == _part, onSelected: (_) => _pick(p)),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: hits == null
              ? const Center(child: CircularProgressIndicator())
              : hits.isEmpty
                  ? EmptyHint(
                      picture: g.image,
                      title: 'Ovde nema ništa',
                      text: app.settings.selected.isEmpty
                          ? 'Izaberi radnje u kojima kupuješ.'
                          : 'Tvoje radnje ne objavljuju cene za ovu grupu.',
                      action: FilledButton(
                        onPressed: () {
                          Navigator.pop(context);
                          currentTab.value = 3;
                        },
                        child: const Text('Izaberi radnje'),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 32),
                      itemCount: hits.length,
                      separatorBuilder: (_, _) => const RowLine(),
                      itemBuilder: (context, i) => ProductTile(hits[i], onTap: () => openProduct(context, hits[i].id)),
                    ),
        ),
      ]),
    );
  }
}
