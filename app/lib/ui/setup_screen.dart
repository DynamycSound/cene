import 'package:flutter/material.dart';

import '../app_state.dart';
import '../data/db_store.dart';
import 'theme.dart';

/// Prvo pokretanje: cene se na Wi-Fi-ju preuzimaju same, na mobilnom internetu na dodir.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  bool _asked = false; // zna se da li sme samo da krene

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final metered = await DbStore.metered();
    if (!mounted) return;
    setState(() => _asked = true);
    if (!metered) {
      await _download();
      return;
    }
    try {
      await app.store.fetchManifest(app.settings.dbUrl); // samo zbog veličine na dugmetu
    } catch (e) {
      debugPrint('veličina baze: $e');
    }
  }

  Future<void> _download() => app.store.download(app.settings.dbUrl);

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ListenableBuilder(
            listenable: app.store,
            builder: (context, _) {
              final s = app.store;
              final busy = s.progress != null || !_asked;
              final p = s.progress ?? 0;
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(32),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Center(
                      child: ClipRRect(
                          borderRadius: BorderRadius.circular(28),
                          child: Image.asset('assets/ikona.webp', width: 128, height: 128)),
                    ),
                    const SizedBox(height: 32),
                    Text('Gde je danas najjeftinije?', textAlign: TextAlign.center, style: context.txt.headlineSmall),
                    gapS,
                    Text('Cene iz zvaničnih cenovnika prodavnica u Srbiji, nove svaki dan.',
                        textAlign: TextAlign.center, style: context.txt.bodyLarge?.copyWith(color: context.boje.muted)),
                    const SizedBox(height: 32),
                    // ista visina u sva tri stanja, da se ekran ne pomera
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 112),
                      child: busy
                          ? Column(children: [
                              const SizedBox(height: 16),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(value: p == 0 || p >= 0.995 ? null : p, minHeight: 8),
                              ),
                              const SizedBox(height: 12),
                              Text(p >= 0.995 ? 'Pripremam cene' : 'Preuzimam cene, ${(p * 100).round()}%'),
                            ])
                          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              if (s.error != null) ...[
                                Text(s.error!,
                                    textAlign: TextAlign.center,
                                    style: context.txt.bodyLarge?.copyWith(color: context.cs.error)),
                                gapM,
                              ],
                              FilledButton(
                                onPressed: _download,
                                child: Text(s.error != null
                                    ? 'Pokušaj ponovo'
                                    : s.remoteMb == null
                                        ? 'Preuzmi cene'
                                        : 'Preuzmi cene (${s.remoteMb!.round()} MB)'),
                              ),
                            ]),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
      );
}
