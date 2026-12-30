import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../data/categories.dart';
import '../data/images.dart';
import '../data/models.dart';
import '../data/settings.dart';
import '../data/web_shops.dart';
import 'theme.dart';

/// Slika proizvoda: iz baze/sajta, inače Open Food Facts po barkodu, inače sličica kategorije.
class ProductImage extends StatelessWidget {
  final String? url;
  final String? ean;
  final String? group;
  final double size;
  const ProductImage({super.key, this.url, this.ean, this.group, this.size = 56});

  double get _r => size > 100 ? 20 : 12;

  /// bez fotografije: prigušena sličica kategorije
  Widget _icon(BuildContext context) {
    final g = group ?? ((ean ?? '').startsWith('v:') ? 'voce' : null);
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.18),
      decoration: BoxDecoration(color: context.boje.soft, borderRadius: BorderRadius.circular(_r)),
      child: g == null
          ? Icon(Icons.shopping_basket_outlined, size: size * 0.4, color: context.boje.muted.withValues(alpha: 0.5))
          : Opacity(opacity: 0.55, child: Image.asset('assets/kategorije/$g.webp', fit: BoxFit.contain)),
    );
  }

  // fotografije pakovanja su na beloj pozadini: bela podloga i u tamnoj temi, da slike izgledaju ujednačeno
  Widget _net(BuildContext context, String u) => CachedNetworkImage(
        imageUrl: u,
        width: size,
        height: size,
        memCacheHeight: (size * MediaQuery.devicePixelRatioOf(context)).round(),
        imageBuilder: (c, img) => Container(
          padding: EdgeInsets.all(size * 0.06),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(_r)),
          child: Image(image: img, fit: BoxFit.contain),
        ),
        placeholder: (c, _) =>
            DecoratedBox(decoration: BoxDecoration(color: c.boje.soft, borderRadius: BorderRadius.circular(_r))),
        errorWidget: (c, url, e) {
          debugPrint('slika nije učitana ($url): $e');
          return _icon(c);
        },
      );

  @override
  Widget build(BuildContext context) {
    if (url != null && url!.isNotEmpty) return _net(context, url!);
    final e = ean;
    if (e == null || e.isEmpty || e.contains(':')) return _icon(context);
    final cached = ProductImages.instance.cached(e);
    if (cached != null) return _net(context, cached);
    if (ProductImages.instance.known(e)) return _icon(context);
    return FutureBuilder<String?>(
      future: ProductImages.instance.forEan(e),
      builder: (c, s) {
        if (s.hasError) debugPrint('slika za $e: ${s.error}');
        return s.data == null ? _icon(c) : _net(c, s.data!);
      },
    );
  }
}

/// lanci za koje postoji logo u `assets/logos/<slug>.png`
const _logos = {
  'aroma', 'dm', 'gigatron', 'gomex', 'idea', 'kengur', 'laguna', 'lidl', 'lilly', 'matijevic', 'maxi', 'metro',
  'okov', 'planeta-sport', 'proleter', 'sumadija', 'tehnomanija', 'univerexport', 'uspon', 'veropoulos',
};

/// Logo lanca na beloj pločici; lanci bez logotipa dobijaju inicijale u boji lanca.
class ChainLogo extends StatelessWidget {
  final Chain? chain;
  final double size;
  const ChainLogo(this.chain, {super.key, this.size = 40});

  /// kratko ime celo („BENU“, „Aman“), duže kao inicijali
  static String initials(String name) {
    final words = name.split(RegExp(r'[\s/]+')).where((w) => w.isNotEmpty && w[0].toUpperCase() != w[0].toLowerCase());
    if (words.isNotEmpty && words.first.length <= 5) return words.first;
    return words.take(2).map((w) => w[0].toUpperCase()).join();
  }

  @override
  Widget build(BuildContext context) {
    final c = chain;
    final r = BorderRadius.circular(size * 0.24);
    if (c != null && _logos.contains(c.slug)) {
      return Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(size * 0.08),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: r,
          border: Border.all(color: context.boje.line),
        ),
        child: Image.asset('assets/logos/${c.slug}.png', fit: BoxFit.contain, filterQuality: FilterQuality.medium),
      );
    }
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c?.color ?? Colors.grey, borderRadius: r),
      padding: EdgeInsets.symmetric(horizontal: size * 0.08),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(initials(c?.name ?? '?'),
            textScaler: TextScaler.noScaling,
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: size * 0.38, height: 1)),
      ),
    );
  }
}

/// Papirna etiketa sa rupicom: samo za najbolju cenu na ekranu.
class PriceTag extends StatelessWidget {
  final double price;
  final double size;
  const PriceTag(this.price, {super.key, this.size = 26});

  @override
  Widget build(BuildContext context) {
    final b = context.boje;
    return CustomPaint(
      painter: _TagPainter(b.tag, context.cs.surface),
      child: Padding(
        padding: EdgeInsets.fromLTRB(size * 1.25, size * 0.36, size * 0.6, size * 0.36),
        child: Text(fmtPrice(price),
            maxLines: 1,
            style: TextStyle(
                color: b.onTag,
                fontSize: size,
                fontWeight: FontWeight.w800,
                height: 1.1,
                fontFeatures: const [FontFeature.tabularFigures()])),
      ),
    );
  }
}

class _TagPainter extends CustomPainter {
  final Color tag, hole;
  _TagPainter(this.tag, this.hole);
  @override
  void paint(Canvas canvas, Size s) {
    final cut = s.height * 0.34;
    const r = Radius.circular(8);
    final p = Path()
      ..moveTo(cut, 0)
      ..lineTo(s.width - 8, 0)
      ..arcToPoint(Offset(s.width, 8), radius: r)
      ..lineTo(s.width, s.height - 8)
      ..arcToPoint(Offset(s.width - 8, s.height), radius: r)
      ..lineTo(cut, s.height)
      ..lineTo(4, s.height - cut + 4)
      ..arcToPoint(Offset(0, s.height - cut - 2), radius: r)
      ..lineTo(0, cut + 2)
      ..arcToPoint(Offset(4, cut - 4), radius: r)
      ..close();
    canvas.drawPath(p, Paint()..color = tag);
    canvas.drawCircle(Offset(s.height * 0.32, s.height / 2), s.height * 0.095, Paint()..color = hole);
  }

  @override
  bool shouldRepaint(_TagPainter o) => o.tag != tag || o.hole != hole;
}

/// Dodavanje na spisak jednim dodirom, bez napuštanja liste.
class AddButton extends StatelessWidget {
  final String ean, name;
  const AddButton(this.ean, this.name, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.list,
        builder: (context, _) {
          final n = app.list.qtyOf(ean);
          return Semantics(
            button: true,
            label: n == 0 ? 'Dodaj na spisak' : 'Na spisku: $n. Dodaj još jedan',
            excludeSemantics: true,
            child: InkResponse(
              radius: 26,
              onTap: () => app.list.add(ean, name),
              child: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle, color: n == 0 ? context.boje.soft : context.cs.primary),
                    child: n == 0
                        ? Icon(Icons.add, size: 22, color: context.cs.primary)
                        : Text('$n',
                            textScaler: TextScaler.noScaling,
                            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: context.cs.onPrimary)),
                  ),
                ),
              ),
            ),
          );
        },
      );
}

/// Omiljeno: srce koje se puni. Omiljeni proizvodi su na početnom ekranu i prvi u pretrazi i kategorijama.
class FavoriteButton extends StatelessWidget {
  final String ean, name;
  const FavoriteButton(this.ean, this.name, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.settings,
        builder: (context, _) {
          final on = app.settings.favorites.containsKey(ean);
          return IconButton(
            tooltip: on ? 'Izbaci iz omiljenih' : 'Dodaj u omiljene',
            isSelected: on,
            icon: Icon(on ? Icons.favorite : Icons.favorite_border, color: on ? context.cs.primary : null),
            onPressed: () => toggleFavorite(context, ean, name),
          );
        },
      );
}

Future<void> toggleFavorite(BuildContext context, String ean, String name) async {
  HapticFeedback.selectionClick();
  final messenger = ScaffoldMessenger.of(context);
  final on = await app.settings.toggleFavorite(ean, name);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
        duration: const Duration(seconds: 2), content: Text(on ? 'U omiljenim, izlaziće prvo.' : 'Izbačeno iz omiljenih.')));
}

/// Količina: minus, broj, plus.
class QtyStepper extends StatelessWidget {
  final int qty;
  final ValueChanged<int> onChanged;
  final bool small; // u redu spiska, ispod cene
  const QtyStepper({super.key, required this.qty, required this.onChanged, this.small = false});

  ButtonStyle? get _style => small
      ? IconButton.styleFrom(minimumSize: const Size(44, 40), padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap)
      : null;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
            style: _style,
            tooltip: qty == 1 ? 'Izbaci' : 'Manje',
            icon: Icon(qty == 1 ? Icons.delete_outline : Icons.remove, size: 22),
            onPressed: () => onChanged(qty - 1)),
        ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 22),
            child: Text('$qty', textAlign: TextAlign.center, style: context.txt.titleMedium)),
        IconButton(style: _style, tooltip: 'Više', icon: const Icon(Icons.add, size: 22), onPressed: () => onChanged(qty + 1)),
      ]);
}

/// Red proizvoda: slika, naziv, gde je najjeftiniji i po kojoj ceni, plus za spisak.
class ProductTile extends StatelessWidget {
  final ProductHit p;
  final VoidCallback onTap;
  const ProductTile(this.p, {super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final o = p.best;
    final price = o?.effective ?? p.bestSelected;
    final per = perUnit(p.name, price ?? p.bestAll);
    final fav = app.settings.favorites.containsKey(p.ean);
    final sub = [if (p.brand.isNotEmpty) p.brand, ?per].join(', ');
    return InkWell(
      onTap: onTap,
      onLongPress: () => toggleFavorite(context, p.ean, p.name),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(side, 10, 8, 10),
        child: Row(children: [
          ProductImage(url: p.image, ean: p.ean, group: p.group, size: 64),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(keepUnits(p.name), maxLines: 2, overflow: TextOverflow.ellipsis, style: context.txt.bodyLarge),
              if (sub.isNotEmpty || fav)
                Row(children: [
                  if (fav) ...[
                    Icon(Icons.favorite, size: 14, color: context.cs.primary, semanticLabel: 'Omiljeno'),
                    const SizedBox(width: 4),
                  ],
                  Expanded(child: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.txt.bodySmall)),
                ]),
              const SizedBox(height: 6),
              if (price != null)
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 2, children: [
                  if (o != null) ChainLogo(o.chain, size: 22),
                  Text(fmtPrice(price), style: context.txt.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                  if (o != null && o.onSale)
                    Text(fmtPrice(o.price), style: context.txt.bodySmall?.copyWith(decoration: TextDecoration.lineThrough)),
                  if (o != null) Text(o.chain.name, style: context.txt.bodySmall),
                ])
              else
                Text('od ${fmtPrice(p.bestAll)}', style: context.txt.titleMedium),
            ]),
          ),
          AddButton(p.ean, p.name),
        ]),
      ),
    );
  }
}

/// Omiljeni proizvod na početnom ekranu: slika, naziv i gde je sada najjeftiniji.
class FavoriteCard extends StatelessWidget {
  final ProductHit p;
  final VoidCallback onTap;
  const FavoriteCard(this.p, {super.key, required this.onTap});

  static const width = 128.0;

  @override
  Widget build(BuildContext context) {
    final o = p.best;
    return SizedBox(
      width: width,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        onLongPress: () => toggleFavorite(context, p.ean, p.name),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Stack(clipBehavior: Clip.none, children: [
            ProductImage(url: p.imageBig ?? p.image, ean: p.ean, group: p.group, size: width),
            Positioned(right: -2, bottom: -2, child: AddButton(p.ean, p.name)),
          ]),
          gapS,
          Row(children: [
            if (o != null) ...[ChainLogo(o.chain, size: 22), const SizedBox(width: 6)],
            Expanded(
              child: Text(o == null ? 'Nema blizu' : fmtPrice(o.effective),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: o == null ? context.txt.bodySmall : context.txt.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            ),
          ]),
          const SizedBox(height: 2),
          Text(keepUnits(p.name), maxLines: 2, overflow: TextOverflow.ellipsis, style: context.txt.bodyMedium),
        ]),
      ),
    );
  }
}

/// linija između redova, uvučena do teksta
class RowLine extends StatelessWidget {
  final double indent;
  const RowLine({super.key, this.indent = side + 64 + 12});
  @override
  Widget build(BuildContext context) => Divider(indent: indent, endIndent: side);
}

class WebProductTile extends StatelessWidget {
  final WebProduct p;
  final Chain? chain;
  final String shopName;
  final VoidCallback onTap;
  const WebProductTile(this.p, {super.key, required this.chain, required this.shopName, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(side, 10, side, 10),
          child: Row(children: [
            ProductImage(url: p.image, size: 64),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(keepUnits(p.name), maxLines: 2, overflow: TextOverflow.ellipsis, style: context.txt.bodyLarge),
                const SizedBox(height: 6),
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 2, children: [
                  ChainLogo(chain, size: 22),
                  Text(fmtPrice(p.price), style: context.txt.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                  if (!p.available) Text('nema na stanju', style: context.txt.bodySmall?.copyWith(color: context.cs.error)),
                ]),
              ]),
            ),
          ]),
        ),
      );
}

Future<void> openUrl(BuildContext context, String url) async {
  final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nema aplikacije koja ovo otvara.')));
  }
}

/// Cena u redu radnje, sa precrtanom redovnom kad je akcija.
class PriceText extends StatelessWidget {
  final Offer o;
  const PriceText(this.o, {super.key});
  @override
  Widget build(BuildContext context) => Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(fmtPrice(o.effective), style: context.txt.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            if (o.onSale)
              Text(fmtPrice(o.price), style: context.txt.bodySmall?.copyWith(decoration: TextDecoration.lineThrough)),
          ]);
}

/// Naslov odeljka, sa opcionim dugmetom desno.
class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? action;
  const SectionTitle(this.text, {super.key, this.action});
  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(side, 24, action == null ? side : 4, action == null ? 8 : 0),
        child: Row(children: [Expanded(child: Text(text, style: context.txt.titleLarge)), ?action]),
      );
}

/// Prazno stanje: slika, kratak naslov i jedna rečenica.
class EmptyHint extends StatelessWidget {
  final IconData? icon;
  final String? picture; // sličica kategorije
  final String title, text;
  final Widget? action;
  const EmptyHint({super.key, this.icon, this.picture, required this.title, required this.text, this.action});
  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (picture != null)
              Image.asset('assets/kategorije/$picture.webp', width: 112, height: 112)
            else
              Icon(icon, size: 56, color: context.boje.muted, weight: 200),
            gapM,
            Text(title, textAlign: TextAlign.center, style: context.txt.titleLarge),
            gapS,
            Text(text, textAlign: TextAlign.center, style: context.txt.bodyMedium?.copyWith(color: context.boje.muted)),
            if (action != null) ...[const SizedBox(height: 24), action!],
          ]),
        ),
      );
}

/// Greška sa dugmetom za ponovni pokušaj.
class ErrorLine extends StatelessWidget {
  final String text;
  final VoidCallback? retry;
  const ErrorLine(this.text, {super.key, this.retry});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(side, 8, 4, 8),
        child: Row(children: [
          Expanded(child: Text(text, style: context.txt.bodyMedium?.copyWith(color: context.cs.error))),
          if (retry != null) TextButton(onPressed: retry, child: const Text('Ponovo')),
        ]),
      );
}

/// Pločica grupe na početnom ekranu.
class CategoryTile extends StatelessWidget {
  final CategoryGroup g;
  final VoidCallback onTap;
  const CategoryTile(this.g, {super.key, required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
        color: context.boje.soft,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 10),
            child: Column(children: [
              Expanded(child: Image.asset('assets/kategorije/${g.image}.webp', fit: BoxFit.contain)),
              const SizedBox(height: 6),
              FittedBox(
                  fit: BoxFit.scaleDown, child: Text(g.name, maxLines: 1, style: context.txt.titleSmall?.copyWith(fontSize: 13))),
            ]),
          ),
        ),
      );
}

String shortDate(DateTime d) {
  final n = DateTime.now();
  final days = DateTime(n.year, n.month, n.day).difference(DateTime(d.year, d.month, d.day)).inDays;
  return switch (days) { 0 => 'danas', 1 => 'juče', _ => '${d.day}.${d.month}.' };
}

String fmtKm(double km) => km < 1 ? '${(km * 1000 / 50).round() * 50} m' : '${km.toStringAsFixed(km < 10 ? 1 : 0).replaceAll('.', ',')} km';

/// Promena adrese baze cena; „Podrazumevana“ vraća GitHub Release adresu.
Future<void> editDbUrl(BuildContext context) async {
  final v = await showDialog<String>(context: context, builder: (_) => const _UrlDialog());
  if (v != null) await app.settings.setDbUrl(v);
}

/// Dijalog drži svoj kontroler, pa ga uništava tek kad se dijalog zaista ukloni (posle animacije).
class _UrlDialog extends StatefulWidget {
  const _UrlDialog();
  @override
  State<_UrlDialog> createState() => _UrlDialogState();
}

class _UrlDialogState extends State<_UrlDialog> {
  late final _c = TextEditingController(text: app.settings.dbUrl);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Adresa baze cena'),
        content: TextField(
          controller: _c,
          keyboardType: TextInputType.url,
          maxLines: 3,
          minLines: 1,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, defaultDbUrl), child: const Text('Vrati staru')),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Otkaži')),
          TextButton(onPressed: () => Navigator.pop(context, _c.text), child: const Text('Sačuvaj')),
        ],
      );
}
