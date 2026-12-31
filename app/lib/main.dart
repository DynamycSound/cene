import 'package:flutter/material.dart';

import 'app_state.dart';
import 'data/db_store.dart';
import 'ui/list_screen.dart';
import 'ui/map_screen.dart';
import 'ui/search_screen.dart';
import 'ui/setup_screen.dart';
import 'ui/stores_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await app.init();
  runApp(const CeneApp());
}

/// aktivna kartica – ekrani mogu da prebace korisnika (npr. „Nađi proizvod“ iz praznog spiska)
final currentTab = ValueNotifier<int>(0);

/// Ekran jedne kartice. Dok se gleda druga, promena se samo zapamti, a računa se tek kad se ova otvori:
/// inače bi svaka kvačica u Radnjama tražila novi spisak, sniženja i mapu odjednom.
mixin TabScreen<T extends StatefulWidget> on State<T> {
  int get tab;
  void refresh();
  bool _stale = false;

  void changed() {
    _stale = currentTab.value != tab;
    if (!_stale) refresh();
  }

  void _opened() {
    if (_stale && currentTab.value == tab) changed();
  }

  @override
  void initState() {
    super.initState();
    currentTab.addListener(_opened);
  }

  @override
  void dispose() {
    currentTab.removeListener(_opened);
    super.dispose();
  }
}

/// tekst u polju za pretragu; dugme „nazad“ ga prazni pre nego što zatvori aplikaciju
final searchText = TextEditingController();

/// koliko je ekrana otvoreno preko kartica; nova baza se menja samo kad nema nijednog
class _Depth extends NavigatorObserver {
  int open = 0;
  @override
  void didPush(Route route, Route? previousRoute) => open++;
  @override
  void didPop(Route route, Route? previousRoute) {
    open--;
    if (open <= 1) app.store.installPending();
  }

  @override
  void didRemove(Route route, Route? previousRoute) => open--;
}

final _depth = _Depth();
bool get atRoot => _depth.open <= 1;

class CeneApp extends StatelessWidget {
  const CeneApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Cene',
        debugShowCheckedModeBanner: false,
        theme: ceneTheme(Brightness.light),
        darkTheme: ceneTheme(Brightness.dark),
        navigatorObservers: [_depth],
        home: const Root(),
      );
}

/// Preuzimanje cena → izbor radnji → aplikacija.
class Root extends StatefulWidget {
  const Root({super.key});
  @override
  State<Root> createState() => _RootState();
}

class _RootState extends State<Root> {
  // odlučuje se jednom: poništen izbor svih radnji kasnije ne vraća na početak
  late bool _picked = app.settings.selected.isNotEmpty;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.store,
        builder: (context, _) {
          if (app.store.db == null) return const SetupScreen();
          if (!_picked) return StoresScreen(onDone: () => setState(() => _picked = true));
          return const HomeShell();
        },
      );
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late final AppLifecycleListener _lifecycle;
  DateTime? _checked;
  // kartica se pravi tek kad se prvi put otvori: mapa inače odmah pita za lokaciju
  final _opened = {0};

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () {
      app.checkPlace();
      refreshPrices();
    });
    refreshPrices();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  /// Na Wi-Fi-ju se nove cene preuzimaju same, u pozadini; na mobilnom se samo ponude (traka na početnom ekranu).
  Future<void> refreshPrices() async {
    final now = DateTime.now();
    if (_checked != null && now.difference(_checked!) < const Duration(hours: 1)) return;
    _checked = now;
    try {
      await app.checkPrices();
    } catch (e) {
      _checked = null; // probaj opet pri sledećem otvaranju; do tada rade sačuvane cene
      app.store.checkFailed(e);
      return;
    }
    if (app.store.updateAvailable && !await DbStore.metered()) {
      await app.store.download(app.settings.dbUrl, install: () => atRoot);
    }
  }

  static const _screens = [SearchScreen(), ListScreen(), MapScreen(), StoresScreen()];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([currentTab, searchText]),
      builder: (context, _) {
        final tab = currentTab.value;
        _opened.add(tab);
        return PopScope(
          canPop: tab == 0 && searchText.text.isEmpty,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (tab == 0) {
              FocusManager.instance.primaryFocus?.unfocus();
              searchText.clear();
            }
            currentTab.value = 0;
          },
          child: Scaffold(
            body: IndexedStack(index: tab, children: [
              for (var i = 0; i < _screens.length; i++) _opened.contains(i) ? _screens[i] : const SizedBox.shrink(),
            ]),
            bottomNavigationBar: DecoratedBox(
              decoration: BoxDecoration(border: Border(top: BorderSide(color: context.boje.line))),
              child: NavigationBar(
                selectedIndex: tab,
                onDestinationSelected: (i) => currentTab.value = i,
                destinations: [
                  const NavigationDestination(icon: Icon(Icons.search), label: 'Traži'),
                  NavigationDestination(
                    icon: ListenableBuilder(
                      listenable: app.list,
                      builder: (context, _) {
                        final n = app.list.items.where((i) => !i.done).length;
                        return Badge(
                          isLabelVisible: n > 0,
                          backgroundColor: context.cs.primary,
                          textColor: context.cs.onPrimary,
                          label: Text('$n'),
                          child: const Icon(Icons.checklist),
                        );
                      },
                    ),
                    label: 'Spisak',
                  ),
                  const NavigationDestination(icon: Icon(Icons.map_outlined), label: 'Mapa'),
                  const NavigationDestination(icon: Icon(Icons.storefront_outlined), label: 'Radnje'),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
