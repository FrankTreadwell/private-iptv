import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/m3u.dart';
import 'package:private_iptv/core/secure_blob.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/core/vpn_core.dart';

/// Changing the IPTV login while the app runs (AppController.resetConnections).
void main() {
  final app = AppController.instance;
  late Directory dir;
  late List<String> log;
  late bool up;
  var failDownloads = 0;
  Completer<void>? holdDownload;

  Settings login(String user) => Settings(
        username: 'p1',
        password: 'x',
        source: PlaylistSource.login,
        iptvServer: 'http://p.example',
        iptvUser: user,
        iptvPass: 'pw',
        usePlaylistEpg: false,
      );
  Map<String, dynamic> payload(String user) => login(user).toSyncPayload().cast<String, dynamic>();
  VpnStatus status() => up
      ? const VpnStatus(state: 'connected', healthy: true, gatewayPort: 1, gatewayToken: 't')
      : VpnStatus.disconnected;
  String loadedUser() => Uri.parse(app.playlist!.channels.first.url).pathSegments[1];
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'timed out; log: $log');
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('login_change');
    debugSecureBlobPath = '${dir.path}/settings.bin';
    log = [];
    up = false;
    failDownloads = 0;
    holdDownload = null;
    app
      ..streamCloseDelay = Duration.zero
      ..stopStreams = (() async => log.add('stop'))
      ..connectVpn = ({required username, required password, required region}) async {
        log.add('connect');
        up = true;
        return status();
      }
      ..disconnectVpn = (() async {
        log.add('drop');
        up = false;
      })
      ..vpnStatus = status
      ..downloadPlaylist = (s) async {
        final user = s.iptvUser;
        log.add('load $user');
        await holdDownload?.future;
        if (failDownloads > 0) {
          failDownloads--;
          throw StateError('provider says no');
        }
        return Playlist([Channel(index: 0, name: 'News', url: 'http://p.example/live/$user/pw/1.ts')]);
      };
  });

  tearDown(() async {
    await app.disconnect();
    await SettingsStore.saveQuietly(app.settings); // let queued saves finish
    debugSecureBlobPath = null;
    await dir.delete(recursive: true);
  });

  test('a new login from the PC replaces the tunnel, streams and channels', () async {
    expect(await app.connectAndLoad(login('old')), isTrue);
    final old = app.playlist!.channels.first;
    final rev = app.loginRev;
    log.clear();
    await app.applyRemoteSettings(payload('new'));
    await until(() => !app.busy && loadedUser() == 'new');
    expect(log, ['stop', 'drop', 'connect', 'load new']);
    expect(app.loginRev, greaterThan(rev));
    expect(app.resetting, isFalse);
    expect(app.currentChannel(old).url, contains('/new/'), reason: 'open screens hold old channels');
  });

  test('a new login arriving while connecting with the old one is not lost', () async {
    holdDownload = Completer();
    final connecting = app.connectAndLoad(login('old'));
    await until(() => log.contains('load old'));
    await app.applyRemoteSettings(payload('new'));
    holdDownload!.complete();
    expect(await connecting, isTrue);
    expect(loadedUser(), 'new');
  });

  test('a new login arriving during a channel refresh is applied afterwards', () async {
    await app.connectAndLoad(login('old'));
    holdDownload = Completer();
    final refresh = app.reloadPlaylist();
    await app.applyRemoteSettings(payload('new'));
    holdDownload!.complete();
    await refresh;
    await until(() => !app.busy && loadedUser() == 'new');
  });

  test('retries by itself when the new login does not load at first', () async {
    await app.connectAndLoad(login('old'));
    failDownloads = 1;
    await app.applyRemoteSettings(payload('new'));
    await until(() => !app.busy && app.error != null);
    expect(loadedUser(), 'old');
    await Future<void>.delayed(const Duration(milliseconds: 5500));
    await until(() => loadedUser() == 'new');
    expect(app.error, isNull);
  });

  test('PC: changing the login resets once; a bad one changes nothing', () async {
    await app.connectAndLoad(login('old'));
    log.clear();
    expect(await app.changePlaylist(login('new').sourceValue), isNull);
    expect(log, ['load new', 'stop', 'drop', 'connect']);
    expect(loadedUser(), 'new');
    log.clear();
    failDownloads = 1;
    expect(await app.changePlaylist(login('bad').sourceValue), contains('provider says no'));
    expect(log, ['load bad']);
    expect(app.settings.iptvUser, 'new');
  });

  test('other changes leave the connection alone', () async {
    await app.connectAndLoad(login('old'));
    log.clear();
    await app.applyRemoteSettings(payload('old')..['show_logos'] = false);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(log, isEmpty);
  });

  test('Disconnect during a reset wins', () async {
    await app.connectAndLoad(login('old'));
    holdDownload = Completer();
    final reset = app.resetConnections();
    await until(() => log.where((l) => l == 'load old').length == 2);
    await app.disconnect();
    holdDownload!.complete();
    expect(await reset, isFalse);
    expect(app.vpnUp, isFalse);
    expect(app.online, isFalse);
  });
}
