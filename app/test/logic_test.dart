import 'dart:convert';
import 'dart:io';

import 'package:cene/data/db.dart';
import 'package:cene/data/images.dart';
import 'package:cene/data/categories.dart';
import 'package:cene/data/location.dart';
import 'package:cene/data/models.dart';
import 'package:cene/data/settings.dart';
import 'package:cene/data/shopping_list.dart';
import 'package:cene/data/web_shops.dart';
import 'package:cene/util/fold.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Chain _c(int id, String slug) => Chain(id, slug, slug, 'gov', Colors.red, null, null);

Offer _o(int pid, int fid, Chain c, double price, {double? sale, String? format}) => Offer(
    productId: pid, formatId: fid, chain: c, formatName: format, price: price, salePrice: sale,
    saleFrom: sale == null ? null : todayInt(DateTime.now().subtract(const Duration(days: 1))),
    saleTo: sale == null ? null : todayInt(DateTime.now().add(const Duration(days: 1))));

void main() {
  test('isključena lokacija: važi poslednje poznato mesto, a ne cela Srbija', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'place': '43.901,20.356'});
    var allowed = 0; // LocationPermission: 0 = denied, 2 = whileInUse
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), (c) async => switch (c.method) {
              'checkPermission' => allowed,
              'isLocationServiceEnabled' => false,
              _ => null, // telefon bez lokacije ne zna ni poslednju
            });
    await Locator.warm();
    expect(Locator.last, isNull); // bez dozvole se ni zapamćeno mesto ne koristi
    allowed = 2;
    await Locator.warm();
    expect((Locator.last?.latitude, Locator.last?.longitude), (43.901, 20.356));
    final r = await Locator.current();
    expect(r.pos, Locator.last);
    expect(r.problem, contains('poslednje poznato mesto'));
  });

  test('fold i reči pretrage (isto kao pipeline)', () {
    expect(fold('Mleko ČOKOLADNO đak Млеко'), 'mleko cokoladno djak mleko');
    expect(searchTokens('Mleka 2,8% Imlek'), ['mlek', '2,8', 'imle']);
    expect(searchTokens('  '), isEmpty);
  });

  test('adrese na ćirilici se prikazuju latinicom', () {
    expect(toLatin('Градско шеталиште 9, Чачак'), 'Gradsko šetalište 9, Čačak');
    expect(toLatin('Љубић, Džona Kenedija'), 'Ljubić, Džona Kenedija');
  });

  test('cena i datum za prikaz', () {
    expect(fmtPrice(1299.9), '1.299,90\u00A0din');
    expect(fmtPrice(57.99), '57,99\u00A0din');
    expect(fmtPrice(13999), '13.999\u00A0din');
    expect(fmtDateInt(20261015), '15.10.2026.');
    expect([1, 3, 5, 11, 12, 21, 22, 25].map((n) => plural(n, 'lancu', 'lanca', 'lanaca')),
        ['1 lancu', '3 lanca', '5 lanaca', '11 lanaca', '12 lanaca', '21 lancu', '22 lanca', '25 lanaca']);
    expect(['MERCATOR', 'UNIVEREXPORT - M', 'Maxi Online'].map(PriceDb.prettyName),
        ['Mercator', 'Univerexport - M', 'Maxi Online']);
  });

  test('cena po kilogramu i litru iz naziva', () {
    expect(perUnit('Kafa mlevena 200 g', 260), '1.300\u00A0din/kg');
    expect(perUnit('Jogurt 2x200g', 40), '100\u00A0din/kg');
    expect(perUnit('Sok 0,5 l', 45.5), '91\u00A0din/l');
    expect(perUnit('Mleko 2,8% 1 l', 150), isNull); // već je litar
    expect(perUnit('Toalet papir 10 rolni', 300), isNull);
    expect(packSize('Set 200 g + 1 l'), isNull); // ne zna se na šta se cena odnosi
  });

  test('akcija važi samo dok traje i samo ako je zaista niža', () {
    final c = _c(1, 'Maxi');
    expect(_o(1, 1, c, 150, sale: 120).effective, 120);
    expect(_o(1, 1, c, 150, sale: 150).onSale, isFalse);
    expect(_o(1, 1, c, 150, sale: 180).effective, 150);
    final past = Offer(productId: 1, formatId: 1, chain: c, price: 150, salePrice: 120, saleFrom: 20200101, saleTo: 20200110);
    expect(past.effective, 150);
  });

  test('adresa sa testiranja preko kabla ne ostaje na telefonu', () {
    expect(AppSettings.isLocalUrl('http://localhost:8765/cene.sqlite.gz'), isTrue);
    expect(AppSettings.isLocalUrl('http://127.0.0.1/x'), isTrue);
    expect(AppSettings.isLocalUrl('http://10.0.2.2:8000/x'), isTrue);
    expect(AppSettings.isLocalUrl(defaultDbUrl), isFalse);
    expect(AppSettings.isLocalUrl('http://192.168.1.5/cene.sqlite.gz'), isFalse); // namerno na kućnoj mreži
  });

  test('pogrešno ukucana adresa naše baze ne ostaje na telefonu', () async {
    // stvarni slučaj sa telefona: „release“ umesto „releases“, pa su cene stajale od oktobra
    const typo = 'https://github.com/DynamycSound/cene/release/download/db/cene.sqlite.gz';
    expect(AppSettings.isOurRepo(typo), isTrue);
    expect(AppSettings.isOurRepo('https://github.com/neko/cene/releases/download/db/cene.sqlite.gz'), isFalse);
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterSecureStorage.setMockInitialValues({});
    for (final (saved, want) in [(typo, defaultDbUrl), ('http://192.168.1.5/cene.sqlite.gz', 'http://192.168.1.5/cene.sqlite.gz')]) {
      SharedPreferences.setMockInitialValues({'db_url': saved});
      final s = AppSettings();
      await s.load();
      expect(s.dbUrl, want);
      expect((await SharedPreferences.getInstance()).getString('db_url'), want == defaultDbUrl ? null : saved);
    }
  });

  test('zvanične kategorije se prepoznaju i velikim slovima i bez kvačica', () {
    for (final g in categoryGroups) {
      for (final c in g.categories) {
        expect(officialCategory(c), c);
        expect(officialCategory(c.toUpperCase()), c);
        expect(officialCategory(fold(c)), c);
      }
    }
    expect(officialCategory('nešto treće'), isNull);
  });

  test('Gigatron: proizvodi iz RSC payload-a prave stranice pretrage', () {
    final page = File('test/fixtures/gigatron_search.html').readAsStringSync();
    final r = parseGigatron(page);
    expect(r.length, 24);
    final first = r.first;
    expect(first.price, 13999);
    expect(first.url, startsWith('https://gigatron.rs/proizvod/'));
    expect(first.image, contains('vtexassets.com'));
    expect(r.where((p) => p.name.toLowerCase().contains('air')).length, greaterThan(5));
  });

  test('Uspon: kartice proizvoda iz HTML-a', () {
    final page = File('test/fixtures/uspon_search.html').readAsStringSync();
    final r = parseUspon(page);
    expect(r, isNotEmpty);
    final p = r.firstWhere((p) => p.name.startsWith('AirFryer Ufesa Jacana'));
    expect(p.price, 17099.0);
    expect(p.url, 'https://www.uspon.rs/artikal/airfryer-ufesa-jacana-10-l-8-programa-crna');
    expect(p.image, 'https://www.uspon.rs/images/products/big/136734.webp');
    expect(r.every((p) => p.price != null && p.price! > 0), isTrue);
  });

  test('Gigatron: provera „da li si čovek“ se ne zaobilazi, nudi se otvaranje sajta', () async {
    final c = MockClient((_) async => http.Response('<title>Just a moment...</title>', 403));
    await expectLater(searchGigatron('laptop', client: c),
        throwsA(isA<WebShopError>().having((e) => e.blocked, 'blocked', isTrue)));
    expect(shopSearchUrl('gigatron', 'laptop lenovo'), 'https://gigatron.rs/pretraga?q=laptop+lenovo');
    final down = MockClient((_) async => http.Response('', 500));
    await expectLater(searchGigatron('laptop', client: down),
        throwsA(isA<WebShopError>().having((e) => e.blocked, 'blocked', isFalse)));
  });

  test('tehnika: traženi proizvod ide pre dodataka za njega, pa po ceni', () {
    WebProduct w(String n, double p) => WebProduct(shop: 'uspon', name: n, url: '', price: p);
    final l = [w('Torba za Laptop 15.6', 1872), w('Laptop Lenovo V15', 88990), w('Punjač za laptop', 3990), w('Laptop Lenovo Slim', 66990)];
    sortWeb(l, 'laptop lenovo');
    expect(l.map((p) => p.price), [66990, 88990, 1872, 3990]);
  });

  test('sličnost naziva tehnike', () {
    expect(nameSimilarity('Air fryer Ufesa Jacana 10l crna', 'AirFryer Ufesa Jacana/10 l/8 programa/crna'), greaterThan(0.5));
    expect(nameSimilarity('Air fryer Ufesa Jacana 10l crna', 'AirFryer Ufesa Jacana/10 l/8 programa/crna'), 1.0);
    expect(nameSimilarity('Ufesa AirFryer Jacana 10L', 'Ufesa Air Fryer Jacana 8L'), 0);
    expect(nameSimilarity('Samsung Galaxy A55 128GB', 'Samsung Galaxy A35 128GB'), 0);
    expect(nameSimilarity('SAMSUNG Galaxy A55 5G 8/128GB Navy', 'Mobilni telefon Samsung Galaxy A55 5G 8GB/128GB plavi'),
        greaterThan(0.8)); // „8/128GB“ = „8GB/128GB“
    expect(compareQuery('AirFryer Ufesa Jacana/10 l/8 programa/crna'), 'AirFryer Ufesa Jacana 10');
  });

  test('slike sa Open Food Facts: upit se završi, rezultat i „nema slike“ se pamte, više istovremenih', () async {
    var calls = 0;
    final imgs = ProductImages.instance
      ..client = MockClient((req) async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final code = req.url.pathSegments.last.replaceAll('.json', '');
        if (code.endsWith('9')) return http.Response('{"status":0}', 404);
        return http.Response(jsonEncode({'product': {'image_front_small_url': 'https://img/$code.jpg'}}), 200);
      });
    final eans = [for (var i = 0; i < 10; i++) '860150011600$i'];
    final r = await Future.wait(eans.map(imgs.forEan)).timeout(const Duration(seconds: 5));
    expect(r.first, 'https://img/8601500116000.jpg');
    expect(r.last, isNull); // 404 -> nema slike
    expect(calls, 10);
    expect(imgs.cached(eans.first), r.first);
    expect(imgs.known(eans.last), isTrue);
    await imgs.forEan(eans.first); // iz keša, bez novog upita
    expect(calls, 10);
    expect(await imgs.forEan('205123'), isNull); // interna šifra – ne traži se
  });

  test('plan kupovine: šta kupiti gde, i ukupno za ceo spisak', () {
    final maxi = _c(1, 'Maxi'), lidl = _c(2, 'Lidl'), roda = _c(3, 'Roda');
    final mleko = ListItem('1', 'mleko', 4), hleb = ListItem('2', 'hleb'), kavijar = ListItem('3', 'kavijar');
    // slučaj sa telefona: Maxi je jeftiniji, ali nema hleb, pa njegov zbir sam za sebe nije cena spiska
    final r = planTrips([mleko, hleb, kavijar], {
      mleko: [_o(1, 1, maxi, 120, sale: 90), _o(1, 2, lidl, 110)],
      hleb: [_o(2, 2, lidl, 65)],
      kavijar: [],
    });
    expect(r.trips.map((t) => t.total), [4 * 110 + 65, 4 * 90 + 65]);
    expect(r.trips.map((t) => t.stops.length), [1, 2]);
    expect({for (final x in r.trips[1].stops) x.chain.name: [for (final l in x.lines) l.$1.name]},
        {'Maxi': ['mleko'], 'Lidl': ['hleb']});
    expect(r.single.map((t) => t.stops.single.chain.name), ['Lidl']);
    expect(r.missing, [kavijar]);
    expect(r.pick(0)!.stops, hasLength(2)); // štedi 80 din
    expect(r.pick(1)!.stops, hasLength(1));

    // druga radnja zbog 5 din se ne predlaže sama, ali može da se izabere
    final r2 = planTrips([mleko, hleb], {
      mleko: [_o(1, 1, maxi, 100), _o(1, 2, lidl, 110)],
      hleb: [_o(2, 1, maxi, 70), _o(2, 2, lidl, 65)],
    });
    expect(r2.pick(0)!.stops.single.chain.name, 'Maxi');
    expect(r2.pick(3)!.total, 465);

    // ista cena: ide se u bližu
    final r3 = planTrips([hleb], {
      hleb: [_o(2, 1, maxi, 65), _o(2, 2, lidl, 65), _o(2, 3, roda, 65)],
    }, km: (o) => {1: 3.0, 2: 0.4, 3: 1.0}[o.formatId]!);
    expect(r3.trips.single.stops.single.chain.name, 'Lidl');

    // nijedna sama nema sve: nudi se samo kupovina koja ima sve
    final r4 = planTrips([mleko, hleb], {mleko: [_o(1, 1, maxi, 100)], hleb: [_o(2, 2, lidl, 65)]});
    expect(r4.trips.single.stops, hasLength(2));
    expect(r4.single, isEmpty);
    expect(planTrips([kavijar], {}).pick(0), isNull);
  });

  test('omiljeni se pamte sa nazivom', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final a = AppSettings();
    await a.load();
    expect(await a.toggleFavorite('860', 'Mleko | 1 l'), isTrue);
    await a.toggleFavorite('861', 'Hleb');
    final b = AppSettings();
    await b.load();
    expect(b.favorites, {'860': 'Mleko | 1 l', '861': 'Hleb'});
    expect(await b.toggleFavorite('860', 'Mleko'), isFalse);
    expect(b.favorites.keys, ['861']);
  });

  test('formati istog lanca su jedan red; format se pominje samo kad se cene razlikuju', () {
    final maxi = _c(1, 'Maxi'), lidl = _c(2, 'Lidl');
    final g = groupByChain([
      _o(1, 1, maxi, 209.99, format: 'Maxi'),
      _o(1, 3, maxi, 199.99, format: 'Shop and Go'),
      _o(1, 4, maxi, 199.99, format: 'Mega Maxi'),
      _o(1, 2, lidl, 205),
    ]);
    expect(g.map((c) => c.chain.name), ['Maxi', 'Lidl']);
    expect(g.first.best.effective, 199.99);
    expect(g.first.formatNote, 'Samo Shop and Go, Mega Maxi, drugde do 209,99\u00A0din');
    expect(g.last.formatNote, isNull);
    final many = groupByChain([
      for (var i = 1; i < 6; i++) _o(1, i, maxi, i < 5 ? 99 : 120, format: 'F$i'),
    ]);
    expect(many.single.formatNote, 'U nekim radnjama do 120\u00A0din');
    expect(keepUnits('Mleko 2,8% 1 l Imlek'), 'Mleko 2,8% 1\u00A0l Imlek');
    expect(keepUnits('Set 3 lonca'), 'Set 3 lonca');
    final same = groupByChain([_o(1, 1, maxi, 99, format: 'Maxi'), _o(1, 4, maxi, 99, format: 'Mega Maxi')]);
    expect(same.single.varies, isFalse);
    expect(same.single.formatNote, isNull);

    // jedna radnja ima jedan cenovnik: cene Maxija i Mega Maxija se ne mešaju, i lanac se ne obilazi dvaput
    final a = ListItem('1', 'a'), b = ListItem('2', 'b');
    final r = planTrips([a, b], {
      a: [_o(1, 1, maxi, 100, format: 'Maxi'), _o(1, 4, maxi, 90, format: 'Mega Maxi')],
      b: [_o(2, 1, maxi, 50, format: 'Maxi'), _o(2, 4, maxi, 70, format: 'Mega Maxi')],
    });
    expect(r.trips.single.total, 150);
    expect(r.trips.single.stops.single.formatName, 'Maxi');
  });
}
