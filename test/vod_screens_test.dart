import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/device.dart';
import 'package:private_iptv/core/gateway.dart';
import 'package:private_iptv/core/m3u.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/core/tmdb.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/vod_genres.dart';
import 'package:private_iptv/core/vod_library.dart';
import 'package:private_iptv/core/vod_versions.dart';
import 'package:private_iptv/core/vpn_core.dart';
import 'package:private_iptv/core/watch_history.dart';
import 'package:private_iptv/ui/home_screen.dart';
import 'package:private_iptv/ui/vod_details_screen.dart';
import 'package:private_iptv/ui/vod_screen.dart';

void main() {
  final app = AppController.instance;
  final lib = VodLibrary.instance;
  final download = lib.downloadCatalog, fetch = lib.fetchText, save = lib.saveLanguages, readSaved = lib.readSaved;
  late List<bool> saved;
  late List<VodKind> downloads;

  VodCatalog make(VodKind k) => VodCatalog(k, [
        'Action',
        'Kids'
      ], [
        for (var i = 0; i < 60; i++)
          VodItem(kind: k, id: '$i', name: '${k == VodKind.movie ? 'Film' : 'Show'} $i', categories: [i % 2], added: 1000 - i, ext: 'mp4'),
      ]);

  setUp(() {
    downloads = [];
    saved = [];
    app.settings = Settings(source: PlaylistSource.login, iptvServer: 'http://p', iptvUser: 'u', iptvPass: 'secret', profiles: [
      Profile(id: 'dad', name: 'Dad'),
      Profile(id: 'kid', name: 'Kid', kind: ProfileKind.restricted),
    ])
      ..activeProfileId = 'dad';
    app.vpn = const VpnStatus(state: 'connected', healthy: true);
    app.gateway = const Gateway(1, 't');
    app.playlist = Playlist([Channel(index: 0, name: 'CNN', url: 'http://p/1.ts', group: 'News')]);
    lib.clear();
    WatchHistory.instance.clear();
    lib.saveLanguages = saved.add; // never the real file
    lib.downloadCatalog = (k, _) async {
      downloads.add(k);
      return make(k);
    };
    lib.fetchText = (_) async => jsonEncode({
          'info': {'plot': 'A plot.'},
          'episodes': {
            '1': [
              {'id': 1, 'episode_num': 1, 'title': 'Pilot'}
            ],
            '2': [
              {'id': 2, 'episode_num': 1, 'title': 'Return'}
            ],
          },
        });
  });
  tearDown(() {
    lib
      ..clear()
      ..downloadCatalog = download
      ..fetchText = fetch
      ..saveLanguages = save
      ..readSaved = readSaved;
    app
      ..settings = Settings()
      ..vpn = VpnStatus.disconnected
      ..gateway = null
      ..playlist = null;
    Device.isTv = false;
    WatchHistory.instance.clear();
  });

  void size(WidgetTester t, double w, double h) {
    t.view.physicalSize = Size(w, h);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  Future<void> home(WidgetTester t) async {
    await t.pumpWidget(const MaterialApp(home: HomeScreen()));
    await t.pumpAndSettle();
  }

  testWidgets('phone: three separate sections, each loaded when first opened', (t) async {
    size(t, 390, 800);
    await home(t);
    expect(find.text('CNN'), findsOneWidget);
    expect(downloads, isEmpty);

    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    expect(downloads, [VodKind.movie]);
    expect(find.text('Film 0'), findsOneWidget);
    expect(find.text('CNN'), findsNothing);

    await t.enterText(find.byType(TextField), 'film 42');
    await t.pump(const Duration(milliseconds: 300));
    await t.pumpAndSettle();
    expect(find.text('1 found'), findsOneWidget);

    await t.tap(find.text('TV Shows'));
    await t.pumpAndSettle();
    expect(downloads, [VodKind.movie, VodKind.series]);
    expect(find.text('Show 0'), findsOneWidget);
    expect(find.textContaining('Film'), findsNothing);

    // Movies kept its search; nothing is downloaded again.
    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    expect(find.text('1 found'), findsOneWidget);
    expect(downloads, hasLength(2));
    expect(t.takeException(), isNull);
  });

  for (final tv in [false, true]) {
    testWidgets('${tv ? 'TV' : 'phone'}: the saved list shows at once, and an update waits until it is not in the way', (t) async {
      Device.isTv = tv;
      size(t, tv ? 960 : 390, tv ? 540 : 800);
      final arrive = Completer<VodCatalog>();
      lib.readSaved = (id) async => (make(id.kind), DateTime.now().subtract(const Duration(days: 1)));
      lib.downloadCatalog = (k, _) {
        downloads.add(k);
        return arrive.future;
      };
      await home(t);
      await t.tap(find.text('Movies'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('Film 0'), findsOneWidget);
      expect(downloads, [VodKind.movie], reason: 'a day old');

      bool onPoster() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<PosterCard>() != null;
      if (tv) {
        for (var i = 0; i < 6 && !onPoster(); i++) {
          await t.sendKeyEvent(i.isEven ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowDown);
          await t.pump(const Duration(milliseconds: 200));
        }
        expect(onPoster(), isTrue);
      } else {
        await t.drag(find.byType(GridView), const Offset(0, -300));
        await t.pump(const Duration(milliseconds: 200));
      }
      final before = [for (final e in find.byType(PosterCard).evaluate()) (e.widget as PosterCard).item.title];
      final old = make(VodKind.movie);
      arrive.complete(VodCatalog(VodKind.movie, old.categories, [
        VodItem(kind: VodKind.movie, id: 'new', name: 'Brand New', categories: const [0], added: 5000),
        ...old.items,
      ]));
      await t.pumpAndSettle();
      // (The progress bar is gone, so a different number may fit.)
      expect([for (final e in find.byType(PosterCard).evaluate().take(6)) (e.widget as PosterCard).item.title], before.take(6));
      if (tv) {
        expect(onPoster(), isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await t.tap(find.text('Show updates'));
      }
      await t.pumpAndSettle();
      expect(find.text('Brand New'), findsOneWidget);
      expect(find.text('Show updates'), findsNothing);
      if (tv) expect(onPoster(), isTrue);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a fresh saved list needs no download, nor the VPN', (t) async {
    size(t, 390, 800);
    app.vpn = VpnStatus.disconnected;
    lib.readSaved = (id) async => (make(id.kind), DateTime.now().subtract(const Duration(hours: 1)));
    await home(t);
    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    expect(find.text('Film 0'), findsOneWidget);
    expect(downloads, isEmpty);
  });

  test('a failed update keeps the saved list and does not hammer the provider', () async {
    lib.readSaved = (id) async => (make(id.kind), DateTime.now().subtract(const Duration(days: 2)));
    lib.downloadCatalog = (k, _) async {
      downloads.add(k);
      throw ProviderHttpException(500);
    };
    for (var i = 0; i < 3; i++) {
      await lib.ensure(VodKind.movie);
    }
    expect(downloads, hasLength(1));
    expect(lib.catalog(VodKind.movie)!.items, hasLength(60));
    expect(lib.error(VodKind.movie), isNull);
  });

  test('after a login change the saved list is updated even if it is new', () async {
    lib.readSaved = (id) async => (make(id.kind), DateTime.now());
    await lib.ensure(VodKind.movie);
    expect(downloads, isEmpty);
    app.settings.iptvUser = 'someone else';
    await lib.ensure(VodKind.movie);
    expect(downloads, [VodKind.movie]);
  });

  testWidgets('categories filter the grid', (t) async {
    size(t, 1280, 800);
    await home(t);
    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    await t.tap(find.text('Kids'));
    await t.pumpAndSettle();
    expect(find.text('Film 1'), findsOneWidget);
    expect(find.text('Film 0'), findsNothing);
  });

  for (final tv in [false, true]) {
    testWidgets('${tv ? 'TV' : 'phone'}: all languages can be shown and hidden again', (t) async {
      Device.isTv = tv;
      size(t, tv ? 960 : 390, tv ? 540 : 800);
      lib.downloadCatalog = (k, _) async {
        downloads.add(k);
        final all = VodCatalog(k, [
          'EN - DRAMA',
          'DE - FILME'
        ], [
          VodItem(kind: k, id: '1', name: 'EN - Heat', categories: const [0], added: 2),
          VodItem(kind: k, id: '2', name: 'DE - Das Boot', categories: const [1], added: 1),
        ]);
        return VodGenres.sort(all, allLanguages: lib.allLanguages);
      };
      Future<void> pick(String label) async {
        if (!tv) {
          await t.tap(find.byTooltip('Categories'));
          await t.pumpAndSettle();
          expect(find.text('DE - FILME'), label.startsWith('Show') ? findsNothing : findsOneWidget);
          await t.tap(find.text(label));
        } else {
          bool on() {
            final c = FocusManager.instance.primaryFocus?.context;
            return c != null && find.descendant(of: find.byWidget(c.findAncestorWidgetOfExactType<ListTile>() ?? c.widget), matching: find.text(label)).evaluate().isNotEmpty &&
                c.findAncestorWidgetOfExactType<ListTile>() != null;
          }

          final keys = [...List.filled(4, LogicalKeyboardKey.arrowLeft), ...List.filled(6, LogicalKeyboardKey.arrowUp), ...List.filled(8, LogicalKeyboardKey.arrowDown)];
          for (final k in keys) {
            if (on()) break;
            await t.sendKeyEvent(k);
            await t.pumpAndSettle();
          }
          expect(on(), isTrue, reason: 'the remote never reached "$label"');
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
        }
        await t.pumpAndSettle();
      }

      await home(t);
      await t.tap(find.text('Movies'));
      await t.pumpAndSettle();
      expect(find.text('Heat'), findsOneWidget);
      expect(find.text('Das Boot'), findsNothing);

      await pick('Show all languages');
      expect(find.text('Das Boot'), findsOneWidget);
      expect(downloads, [VodKind.movie, VodKind.movie]); // not the shows too
      await pick('English, Italian & anime only');
      expect(find.text('Das Boot'), findsNothing);
      expect(find.text('Heat'), findsOneWidget);
      expect(saved, [true, false]);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('genres first, then the Italian categories; TMDB updates them in place', (t) async {
    size(t, 1280, 1000);
    addTearDown(TmdbGenres.instance.clear);
    lib.downloadCatalog = (k, _) async => VodGenres.sort(VodCatalog(k, [
          'EN - HORROR',
          'IT - WESTERN',
          'NETFLIX MOVIES'
        ], [
          VodItem(kind: k, id: '1', name: 'EN - Alien', categories: const [0], added: 3, tmdb: 11),
          VodItem(kind: k, id: '2', name: 'IT - Django', categories: const [1], added: 2, tmdb: 12),
          VodItem(kind: k, id: '3', name: 'NF - Mank', categories: const [2], added: 1, tmdb: 13),
          VodItem(kind: k, id: '4', name: 'EN - Roma', categories: const [0], added: 1, tmdb: 14),
        ]));
    await home(t);
    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    double y(String s) => t.getTopLeft(find.text(s)).dy;
    expect(find.text('NETFLIX MOVIES'), findsNothing);
    expect(y('Horror') < y('Other') && y('Other') < y('Italian') && y('Italian') < y('IT - WESTERN'), isTrue);
    await t.tap(find.text('Horror'));
    await t.pumpAndSettle();
    expect(find.text('Alien'), findsOneWidget);
    expect(find.text('Mank'), findsNothing);
    expect(find.text('Roma'), findsOneWidget); // nobody knows it's Spanish yet

    await t.runAsync(() => TmdbGenres.instance.receive(TmdbGenres.encode({
          11: TmdbMovie(const [27, 878], 'en', DateTime.now().millisecondsSinceEpoch ~/ 86400000),
          13: TmdbMovie(const [18], 'en', DateTime.now().millisecondsSinceEpoch ~/ 86400000),
          14: TmdbMovie(const [18], 'es', DateTime.now().millisecondsSinceEpoch ~/ 86400000),
        })));
    await t.pumpAndSettle();
    expect(find.text('Alien'), findsOneWidget); // still in Horror
    expect(find.text('Roma'), findsNothing);
    expect(find.text('Sci-Fi & Fantasy'), findsOneWidget);
    expect(find.text('Other'), findsNothing);
    await t.tap(find.text('Drama'));
    await t.pumpAndSettle();
    expect(find.text('Mank'), findsOneWidget);
    expect(find.text('Roma'), findsNothing);
    await t.tap(find.text('IT - WESTERN'));
    await t.pumpAndSettle();
    expect(find.text('Django'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final tv in [false, true]) {
    testWidgets('${tv ? 'TV' : 'phone'}: sorting', (t) async {
      Device.isTv = tv;
      size(t, tv ? 960 : 400, tv ? 540 : 900);
      lib.downloadCatalog = (k, _) async => VodCatalog(k, [
            'Action'
          ], [
            VodItem(kind: k, id: '1', name: 'Beta', categories: const [0], added: 3, released: 20200101, rating: 5),
            VodItem(kind: k, id: '2', name: 'Alpha', categories: const [0], added: 2, released: 20100101, rating: 7),
            VodItem(kind: k, id: '3', name: 'Gamma', categories: const [0], added: 1, released: 20260101, rating: 6),
          ]);
      List<String> order() => [for (final e in find.byType(PosterCard).evaluate()) (e.widget as PosterCard).item.title];
      await home(t);
      await t.tap(find.text('Movies'));
      await t.pumpAndSettle();
      expect(order(), ['Beta', 'Alpha', 'Gamma']);
      expect(find.byTooltip('Sort'), findsNothing); // recently added
      if (!tv) {
        await t.tap(find.byTooltip('Categories'));
        await t.pumpAndSettle();
      }
      await t.tap(find.text('All movies'));
      await t.pumpAndSettle();
      expect(order(), ['Gamma', 'Beta', 'Alpha']);
      if (tv) {
        bool onPoster() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<PosterCard>() != null;
        for (var i = 0; i < 6 && !onPoster(); i++) {
          await t.sendKeyEvent(i.isEven ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowDown);
          await t.pumpAndSettle();
        }
        expect(onPoster(), isTrue);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await t.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'sort');
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(find.text('A–Z'), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await t.tap(find.byTooltip('Sort'));
        await t.pumpAndSettle();
        await t.tap(find.text('Highest rated'));
      }
      await t.pumpAndSettle();
      expect(order(), ['Alpha', 'Gamma', 'Beta']);
      if (tv) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown); // back to the posters
        await t.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<PosterCard>(), isNotNull);
      }
      await t.tap(find.byTooltip('Sort'));
      await t.pumpAndSettle();
      await t.tap(find.text('A–Z'));
      await t.pumpAndSettle();
      expect(order(), ['Alpha', 'Beta', 'Gamma']);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('TV: the remote reaches the grid, scrolls it and opens a title', (t) async {
    Device.isTv = true;
    size(t, 960, 540);
    await home(t);
    await t.tap(find.text('TV Shows'));
    await t.pumpAndSettle();
    bool onPoster() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<PosterCard>() != null;
    for (var i = 0; i < 6 && !onPoster(); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
    }
    expect(onPoster(), isTrue);
    for (var i = 0; i < 6; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      expect(onPoster(), isTrue, reason: 'Down number $i left the grid');
    }
    expect(find.text('Show 0'), findsNothing); // scrolled
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.byType(VodDetailsScreen), findsOneWidget);
    expect(find.text('Pilot'), findsOneWidget);
    await t.tap(find.text('Season 2'));
    await t.pumpAndSettle();
    expect(find.text('Return'), findsOneWidget);
    expect(find.text('Pilot'), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final tv in [false, true]) {
    testWidgets('${tv ? 'TV' : 'phone'}: copies are one entry, 4K first; a show gets missing episodes from another copy', (t) async {
      Device.isTv = tv;
      size(t, tv ? 960 : 400, tv ? 540 : 900);
      lib.downloadCatalog = (k, _) async => VodVersions.merge(
          VodCatalog(k, [
            'EN - ALL'
          ], [
            VodItem(kind: k, id: '1', name: 'EN - Heat (1995)', categories: const [0], added: 2, tmdb: 5, genres: 4, ext: 'mkv'),
            VodItem(kind: k, id: '2', name: '4K-EN - Heat (1995)', categories: const [0], added: 1, tmdb: 5, genres: 4, ext: 'mkv'),
          ]),
          dolbyVision: true);
      final asked = <String>[];
      lib.fetchText = (url) async {
        final uhd = url.contains('id%3D2') || url.contains('id=2');
        asked.add(uhd ? '4K' : 'HD');
        return jsonEncode({
          'info': {'plot': uhd ? 'Sharp.' : 'Plain.'},
          'episodes': {
            if (!uhd)
              '1': [
                {'id': 10, 'episode_num': 1, 'title': 'Pilot'}
              ],
            '2': [
              {'id': uhd ? 20 : 11, 'episode_num': 1, 'title': uhd ? 'Return in 4K' : 'Return'}
            ],
          },
        });
      };
      bool chosen(String label) => t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label)).selected;

      await home(t);
      await t.tap(find.text('Movies'));
      await t.pumpAndSettle();
      expect(find.text('Heat'), findsOneWidget);
      expect(find.text('4K'), findsOneWidget);
      await t.tap(find.text('Heat'));
      await t.pumpAndSettle();
      expect(asked, ['4K']);
      expect(chosen('4K · English'), isTrue);
      expect(find.text('Sharp.'), findsOneWidget);
      if (tv) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown); // from Play
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await t.tap(find.text('HD · English'));
      }
      await t.pumpAndSettle();
      expect(chosen('HD · English'), isTrue);
      expect(find.text('Plain.'), findsOneWidget);
      Navigator.of(t.element(find.byType(VodDetailsScreen))).pop();
      await t.pumpAndSettle();

      await t.tap(find.text('TV Shows'));
      await t.pumpAndSettle();
      await t.tap(find.text('Heat'));
      await t.pumpAndSettle();
      expect(find.text('Season 1'), findsOneWidget); // only the HD copy has it
      await t.tap(find.text('Season 2'));
      await t.pumpAndSettle();
      expect(find.text('Return in 4K'), findsOneWidget);
      expect(find.text('Return'), findsNothing);
      await t.tap(find.text('HD · English'));
      await t.pumpAndSettle();
      expect(find.text('Return'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  bool focused(Finder f) {
    final c = FocusManager.instance.primaryFocus?.context;
    return c != null && find.ancestor(of: find.byWidget(c.widget), matching: f).evaluate().isNotEmpty;
  }

  testWidgets('phone: a favorite and a started movie get their own lists, and leave them', (t) async {
    size(t, 390, 900);
    final h = WatchHistory.instance;
    await home(t);
    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    expect(find.text('Favorites'), findsNothing);
    await t.tap(find.text('Film 3'));
    await t.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
    await t.tap(find.text('Add to favorites'));
    h.recorder(lib.catalog(VodKind.movie)!.items[3]).update(const Duration(minutes: 42), const Duration(minutes: 100), settle: true);
    await t.pumpAndSettle();
    expect(find.text('In favorites'), findsOneWidget);
    expect(find.text('Resume at 42:00'), findsOneWidget);
    expect(find.text('Start over'), findsOneWidget);
    Navigator.of(t.element(find.byType(VodDetailsScreen))).pop();
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.star), findsNWidgets(2)); // the list's button and the poster
    await t.tap(find.text('Favorites'));
    await t.pumpAndSettle();
    expect(find.byType(PosterCard), findsOneWidget);
    await t.tap(find.text('Continue watching').first);
    await t.pumpAndSettle();
    expect(find.text('58 min left'), findsOneWidget);
    await t.tap(find.text('Film 3'));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove from Continue watching'));
    await t.pumpAndSettle();
    Navigator.of(t.element(find.byType(VodDetailsScreen))).pop();
    await t.pumpAndSettle();
    expect(find.text('Continue watching'), findsNothing);
    expect(find.text('Recently added'), findsOneWidget);
    expect(find.text('Film 0'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('TV: the remote starts on the episode that is next, and can mark one as watched', (t) async {
    Device.isTv = true;
    size(t, 960, 540);
    final h = WatchHistory.instance;
    await home(t);
    await t.tap(find.text('TV Shows'));
    await t.pumpAndSettle();
    await t.tap(find.text('Show 0'));
    await t.pumpAndSettle();
    expect(find.text('Play S1 E1'), findsOneWidget);
    expect(focused(find.byKey(const ValueKey('play'))), isTrue);
    for (var i = 0; i < 6 && !focused(find.byType(ListTile)); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
    }
    expect(focused(find.byType(ListTile)), isTrue);
    for (var i = 0; i < 3 && !focused(find.byTooltip('Mark as watched')); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    final show = lib.catalog(VodKind.series)!.items[0];
    expect(h.episode(show, 1, 1)!.done, isTrue);
    expect(find.text('Play S2 E1'), findsOneWidget);
    Navigator.of(t.element(find.byType(VodDetailsScreen))).pop();
    await t.pumpAndSettle();
    await t.tap(find.text('Continue watching'));
    await t.pumpAndSettle();
    expect(find.text('S2 E1 · Next episode'), findsOneWidget);
    await t.tap(find.text('Show 0'));
    await t.pumpAndSettle();
    expect(find.text('Return'), findsOneWidget, reason: 'opens at season 2');
    expect(t.takeException(), isNull);
  });

  testWidgets('TV: coming back to Continue watching, the remote is on a poster', (t) async {
    Device.isTv = true;
    size(t, 960, 540);
    final h = WatchHistory.instance;
    await home(t);
    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    final items = lib.catalog(VodKind.movie)!.items;
    void watch(int i) => h.recorder(items[i]).update(const Duration(minutes: 42), const Duration(minutes: 100), settle: true);
    for (var i = 0; i < 3; i++) {
      watch(i);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 3)));
    }
    await t.pumpAndSettle();
    await t.tap(find.text('Continue watching'));
    await t.pumpAndSettle();
    List<String> order() => [for (final e in find.byType(PosterCard).evaluate()) (e.widget as PosterCard).item.title];
    expect(order(), ['Film 2', 'Film 1', 'Film 0']);
    for (var i = 0; i < 8 && !focused(find.byKey(const ValueKey('0'))); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.byType(VodDetailsScreen), findsOneWidget);
    h.recorder(items[0]).update(const Duration(minutes: 50), const Duration(minutes: 100), settle: true);
    Navigator.of(t.element(find.byType(VodDetailsScreen))).pop();
    await t.pumpAndSettle();
    expect(order(), ['Film 0', 'Film 2', 'Film 1']);
    expect(focused(find.byType(PosterCard)), isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('restricted profiles get Live TV only, also when switched while a title is open', (t) async {
    size(t, 390, 800);
    await home(t);
    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    await t.tap(find.text('Film 0'));
    await t.pumpAndSettle();
    expect(find.text('A plot.'), findsOneWidget);
    app.settings.activeProfileId = 'kid';
    app.notifyListeners();
    await t.pumpAndSettle();
    expect(find.byType(VodDetailsScreen), findsNothing);
    expect(find.text('Movies'), findsNothing);
    expect(find.byType(VodScreen), findsNothing);
  });

  testWidgets('a failed load says why, without the password, and can be retried', (t) async {
    size(t, 390, 800);
    lib.downloadCatalog = (_, x) async => throw Exception('failed: ${x.vodStreamsUrl}');
    await home(t);
    await t.tap(find.text('Movies'));
    await t.pumpAndSettle();
    expect(find.textContaining("Couldn't load"), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    lib.downloadCatalog = (k, _) async => make(k);
    await t.tap(find.text('Try again'));
    await t.pumpAndSettle();
    expect(find.text('Film 0'), findsOneWidget);
  });

  test('an answer for an earlier login is dropped', () async {
    final slow = Completer<VodCatalog>();
    lib.downloadCatalog = (_, __) => slow.future;
    final loading = lib.reload(VodKind.movie);
    app.settings.iptvUser = 'other';
    app.notifyListeners();
    slow.complete(make(VodKind.movie));
    await loading;
    expect(lib.catalog(VodKind.movie), isNull);
    expect(lib.loading(VodKind.movie), isFalse);
  });

  test('nothing loads while the VPN is down', () async {
    app.vpn = VpnStatus.disconnected;
    await lib.ensure(VodKind.movie);
    expect(downloads, isEmpty);
    expect(lib.details(VodItem(kind: VodKind.movie, id: '1', name: 'x')), throwsA(isA<VodException>()));
  });
}
