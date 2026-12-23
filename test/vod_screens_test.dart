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
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/vod_library.dart';
import 'package:private_iptv/core/vpn_core.dart';
import 'package:private_iptv/ui/home_screen.dart';
import 'package:private_iptv/ui/vod_details_screen.dart';
import 'package:private_iptv/ui/vod_screen.dart';

void main() {
  final app = AppController.instance;
  final lib = VodLibrary.instance;
  final download = lib.downloadCatalog, fetch = lib.fetchText;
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
    app.settings = Settings(source: PlaylistSource.login, iptvServer: 'http://p', iptvUser: 'u', iptvPass: 'secret', profiles: [
      Profile(id: 'dad', name: 'Dad'),
      Profile(id: 'kid', name: 'Kid', kind: ProfileKind.restricted),
    ])
      ..activeProfileId = 'dad';
    app.vpn = const VpnStatus(state: 'connected', healthy: true);
    app.gateway = const Gateway(1, 't');
    app.playlist = Playlist([Channel(index: 0, name: 'CNN', url: 'http://p/1.ts', group: 'News')]);
    lib.clear();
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
      ..fetchText = fetch;
    app
      ..settings = Settings()
      ..vpn = VpnStatus.disconnected
      ..gateway = null
      ..playlist = null;
    Device.isTv = false;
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
