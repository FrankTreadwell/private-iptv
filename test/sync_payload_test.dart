import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/settings_store.dart';

void main() {
  Settings pc() => Settings(
        username: 'p1234567',
        password: 'pia-secret',
        region: 'us_east',
        source: PlaylistSource.login,
        iptvServer: 'http://p.example:8080',
        iptvUser: 'bob',
        iptvPass: 'iptv-secret',
        epgUrl: 'https://e/guide.xml.gz',
        usePlaylistEpg: false,
        showLogos: false,
        favorites: ['CNN\u0001cnn.us'],
        guideMaps: {'CNN\u0001cnn.us': const GuideMapping(url: 'https://pub', id: 'cnn', name: 'CNN · Pub')},
        remember: false,
      )..syncState = '{"priv":"PC-SERVER-KEY"}';

  test('payload carries everything configured, but not device-local sync state', () {
    final json = jsonEncode(pc().toSyncPayload());
    expect(json, isNot(contains('PC-SERVER-KEY')));
    final phone = Settings()..syncState = '{"priv":"PHONE-KEY"}';
    phone.applySyncPayload(jsonDecode(json) as Map<String, dynamic>);
    expect(phone.username, 'p1234567');
    expect(phone.password, 'pia-secret');
    expect(phone.region, 'us_east');
    expect(phone.effectivePlaylistUrl, pc().effectivePlaylistUrl);
    expect(phone.epgUrl, 'https://e/guide.xml.gz');
    expect(phone.usePlaylistEpg, isFalse);
    expect(phone.showLogos, isFalse);
    expect(phone.favorites, ['CNN\u0001cnn.us']);
    expect(phone.guideMaps['CNN\u0001cnn.us']!.id, 'cnn');
    expect(phone.syncState, '{"priv":"PHONE-KEY"}');
    expect(phone.remember && phone.autoConnect, isTrue); // phone keeps last settings for offline use
    expect(phone.complete, isTrue);
  });

  test('PC without PIA credentials in memory does not wipe the phone\'s', () {
    final phone = Settings(username: 'p1', password: 'old');
    phone.applySyncPayload((pc()
          ..username = ''
          ..password = '')
        .toSyncPayload()
        .cast<String, dynamic>());
    expect(phone.username, 'p1');
    expect(phone.password, 'old');
  });

  test('fingerprints separate VPN, playlist and guide changes', () {
    final a = pc(), b = pc()..favorites = [];
    expect(a.vpnFingerprint, b.vpnFingerprint);
    expect(a.playlistFingerprint, b.playlistFingerprint);
    expect(a.guideFingerprint, isNot(b.guideFingerprint));
  });
}
