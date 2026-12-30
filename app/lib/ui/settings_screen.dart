import 'package:flutter/material.dart';

import '../agent/openrouter.dart';
import '../app_state.dart';
import '../data/models.dart';
import '../data/settings.dart';
import 'theme.dart';
import 'widgets.dart';

/// Opcije: osvežavanje cena, AI pomoćnik i (sklopljeno) adresa baze.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _key = TextEditingController(text: app.settings.apiKey ?? '');
  bool _showKey = false;
  List<FreeModel>? _models;
  String? _modelsError;
  bool _loadingModels = false;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  Future<void> _refresh() async {
    if (await app.store.download(app.settings.dbUrl) && mounted) _snack('Cene su osvežene.');
  }

  Future<void> _pickModel() async {
    if (_models == null) {
      setState(() {
        _loadingModels = true;
        _modelsError = null;
      });
      try {
        _models = await OpenRouter.freeToolModels();
      } catch (e) {
        debugPrint('modeli: $e');
        _modelsError = 'Spisak modela nije učitan. Pokušaj ponovo.';
      }
      if (!mounted) return;
      setState(() => _loadingModels = false);
      if (_models == null) return;
    }
    final s = app.settings;
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (c, sc) => ListView(controller: sc, children: [
          for (final (id, name) in [
            (defaultModel, 'Automatski izbor'),
            for (final m in _models!) (m.id, m.name),
          ])
            ListTile(
              title: Text(name),
              trailing: id == s.modelId ? Icon(Icons.check, color: c.cs.primary) : null,
              onTap: () => Navigator.pop(c, id),
            ),
        ]),
      ),
    );
    if (picked != null) await s.setModel(picked);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Opcije')),
        body: ListenableBuilder(
          listenable: Listenable.merge([app.settings, app.store]),
          builder: (context, _) => ListView(padding: const EdgeInsets.only(bottom: 32), children: [
            ..._prices(context),
            const Divider(indent: side, endIndent: side),
            ..._ai(context),
            const Divider(indent: side, endIndent: side),
            _advanced(context),
            Padding(
              padding: const EdgeInsets.fromLTRB(side, 24, side, 0),
              child: Text(
                'Cene: cenovnici trgovaca na data.gov.rs, za tehniku sajtovi Gigatron i Uspon. '
                'Mapa i radnje: © OpenStreetMap saradnici. Slike: Open Food Facts i sajtovi prodavnica.',
                style: context.txt.bodySmall,
              ),
            ),
          ]),
        ),
      );

  List<Widget> _prices(BuildContext context) {
    final st = app.store;
    final b = st.builtAt;
    final products = int.tryParse(st.db?.meta['products'] ?? '');
    return [
      ListTile(
        contentPadding: const EdgeInsets.fromLTRB(side, 4, 8, 4),
        title: Text('Cene', style: context.txt.titleMedium),
        subtitle: Text(
            st.progress != null
                ? 'Preuzimam, ${(st.progress! * 100).round()}%'
                : [
                    if (b != null) 'od ${b.day}.${b.month}.${b.year}. u ${b.hour}:${b.minute.toString().padLeft(2, '0')}',
                    if (products != null) '${fmtPrice(products.toDouble()).replaceAll('\u00A0din', '')} proizvoda',
                  ].join(', '),
            style: context.txt.bodySmall),
        trailing: TextButton(onPressed: st.progress == null ? _refresh : null, child: const Text('Osveži')),
      ),
      if (st.progress != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(side, 0, side, 16),
          child: LinearProgressIndicator(value: st.progress == 0 ? null : st.progress),
        ),
      if (st.error != null) ErrorLine(st.error!, retry: _refresh),
    ];
  }

  List<Widget> _ai(BuildContext context) {
    final s = app.settings;
    return [
      SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: side, vertical: 4),
        title: Text('AI pomoćnik', style: context.txt.titleMedium),
        subtitle: Text('Pitaš običnim rečima, npr. „gde su najjeftiniji mleko i hleb“', style: context.txt.bodySmall),
        value: s.aiEnabled,
        onChanged: s.setAi,
      ),
      if (s.aiEnabled) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(side, 8, side, 0),
          child: TextField(
            controller: _key,
            obscureText: !_showKey,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'OpenRouter ključ',
              helperText: 'Čuva se šifrovan samo na ovom telefonu.',
              suffixIcon: IconButton(
                tooltip: _showKey ? 'Sakrij' : 'Prikaži',
                icon: Icon(_showKey ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                onPressed: () => setState(() => _showKey = !_showKey),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, side, 8),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            TextButton(onPressed: () => openUrl(context, 'https://openrouter.ai/keys'), child: const Text('Napravi ključ')),
            FilledButton(
              onPressed: () async {
                await s.setApiKey(_key.text);
                if (mounted) _snack(s.apiKey == null ? 'Ključ je obrisan.' : 'Ključ je sačuvan.');
              },
              child: const Text('Sačuvaj'),
            ),
          ]),
        ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: side),
          title: const Text('Model'),
          subtitle: Text(_modelsError ?? (s.modelId == defaultModel ? 'Automatski izbor' : s.modelId),
              style: context.txt.bodySmall?.copyWith(color: _modelsError == null ? null : context.cs.error)),
          trailing: _loadingModels
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.chevron_right),
          onTap: _loadingModels ? null : _pickModel,
        ),
      ],
    ];
  }

  /// druga adresa baze služi samo za testiranje; kad je uključena, odeljak je odmah otvoren
  Widget _advanced(BuildContext context) {
    final s = app.settings, st = app.store;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        initiallyExpanded: s.customDbUrl,
        tilePadding: const EdgeInsets.symmetric(horizontal: side),
        title: Text('Napredno', style: context.txt.titleMedium),
        children: [
          ListTile(
            contentPadding: const EdgeInsets.fromLTRB(side, 0, 8, 0),
            title: const Text('Adresa baze cena'),
            subtitle: Text(s.customDbUrl ? s.dbUrl : 'GitHub, objavljuje se svaki dan', style: context.txt.bodySmall),
            trailing: s.customDbUrl
                ? TextButton(
                    onPressed: () async {
                      await s.setDbUrl('');
                      await _refresh();
                    },
                    child: const Text('Vrati'))
                : null,
            onTap: () => editDbUrl(context),
          ),
          if (st.errorDetail != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(side, 0, side, 8),
              child: SelectableText(st.errorDetail!, style: context.txt.bodySmall),
            ),
        ],
      ),
    );
  }
}
