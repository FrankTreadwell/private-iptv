import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/daily_check.dart';
import 'package:private_iptv/core/gateway.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/core/tmdb.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/vod_library.dart';
import 'package:private_iptv/core/vpn_core.dart';

void main() {
  final app = AppController.instance, lib = VodLibrary.instance, check = DailyCheck.instance;
  final download = lib.downloadCatalog;
  final loaded = <VodKind>[];
  final saved = <DateTime>[];
  late DateTime now;
  var broken = <VodKind>{};
  var streaming = false;

  setUp(() {
    loaded.clear();
    saved.clear();
    broken = {};
    streaming = false;
    now = DateTime(2026, 12, 24, 1, 29);
    app
      ..settings = (Settings()
        ..source = PlaylistSource.login
        ..iptvServer = 'http://tv.example'
        ..iptvUser = 'u'
        ..iptvPass = 'p'
        ..tmdbKey = 'ab' * 16)
      ..gateway = const Gateway(1, 't')
      ..isStreaming = (() => streaming)
      ..vpn = const VpnStatus(state: 'connected', healthy: true);
    TmdbGenres.instance
      ..clear()
      ..fetch = (_) async => Uint8List.fromList('{}'.codeUnits);
    lib
      ..clear()
      ..downloadCatalog = (k, _) async {
        loaded.add(k);
        if (broken.contains(k)) throw ProviderHttpException(500);
        return VodCatalog(k, const [], const []);
      };
    check
      ..reset(done: DateTime(2026, 12, 23, 1, 30))
      ..now = (() => now)
      ..save = saved.add;
  });
  tearDown(() {
    lib
      ..clear()
      ..downloadCatalog = download;
    TmdbGenres.instance.clear();
    app
      ..settings = Settings()
      ..gateway = null
      ..isStreaming = null
      ..vpn = VpnStatus.disconnected;
  });

  test('runs once at 1:30 AM, and again the next night', () async {
    await check.tick();
    expect(loaded, isEmpty, reason: '1:29');
    now = DateTime(2026, 12, 24, 1, 30);
    await check.tick();
    expect(loaded, VodKind.values);
    expect(saved, [now]);
    expect(lib.catalog(VodKind.movie), isNull, reason: 'not kept in memory for nothing');
    now = DateTime(2026, 12, 24, 23, 59);
    await check.tick();
    expect(loaded, hasLength(2));
    now = DateTime(2026, 12, 25, 1, 31);
    await check.tick();
    expect(loaded, hasLength(4));
  });

  test('waits for the VPN and for a stream to end, then makes up for it', () async {
    now = DateTime(2026, 12, 24, 1, 30);
    streaming = true;
    await check.tick();
    streaming = false;
    app.vpn = VpnStatus.disconnected;
    await check.tick();
    expect(loaded, isEmpty);
    app.vpn = const VpnStatus(state: 'connected', healthy: true);
    now = DateTime(2026, 12, 24, 9, 12);
    await check.tick();
    expect(loaded, VodKind.values);
  });

  test('after a failure only the failed list is tried again, half an hour later', () async {
    now = DateTime(2026, 12, 24, 1, 30);
    broken = {VodKind.series};
    await check.tick();
    expect(loaded, hasLength(2));
    expect(saved, isEmpty);
    expect(lib.error(VodKind.series), isNull, reason: 'the section still loads by itself when opened');
    now = DateTime(2026, 12, 24, 1, 45);
    await check.tick();
    expect(loaded, hasLength(2));
    broken = {};
    now = DateTime(2026, 12, 24, 2, 1);
    await check.tick();
    expect(loaded, [...VodKind.values, VodKind.series]);
    expect(saved, [now]);
  });

  test('does nothing without a TMDB key', () async {
    app.settings.tmdbKey = '';
    now = DateTime(2026, 12, 24, 1, 30);
    await check.tick();
    expect(loaded, isEmpty);
  });
}
