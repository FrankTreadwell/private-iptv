import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/epg.dart';
import 'package:private_iptv/core/gateway.dart';
import 'package:private_iptv/core/settings_store.dart';

void main() {
  test('provider login builds get.php and xmltv.php URLs', () {
    final s = Settings(source: PlaylistSource.login, iptvServer: 'provider.example:8080/', iptvUser: 'bob', iptvPass: 'p&ss w');
    expect(s.effectivePlaylistUrl, 'http://provider.example:8080/get.php?username=bob&password=p%26ss+w&type=m3u_plus&output=ts');
    expect(s.providerEpgUrls, ['http://provider.example:8080/xmltv.php?username=bob&password=p%26ss+w']);
    final m3u = Settings(playlistUrl: 'http://x/list.m3u');
    expect(m3u.effectivePlaylistUrl, 'http://x/list.m3u');
    expect(m3u.providerEpgUrls, isEmpty);
    expect(Settings(source: PlaylistSource.login, iptvServer: 'a').effectivePlaylistUrl, '');
  });

  test('normalizeServer strips pasted API paths', () {
    expect(Settings.normalizeServer('https://p.example/get.php?username=a'), 'https://p.example');
    expect(Settings.normalizeServer('p.example:25461'), 'http://p.example:25461');
    expect(Settings.normalizeServer('http://p.example/sub/player_api.php'), 'http://p.example/sub');
  });

  test('gateway keeps user:pass@ credentials', () {
    const gw = Gateway(1234, 'tok');
    expect(gw.fetch('http://bob:p%40ss@host:81/list.m3u?a=1'), 'http://127.0.0.1:1234/f/tok/http/bob:p%40ss@host:81/list.m3u?a=1');
    expect(gw.fetch('http://host/x'), 'http://127.0.0.1:1234/f/tok/http/host/x');
  });

  test('redactUrl hides passwords', () {
    expect(redactUrl('http://h/xmltv.php?username=bob&password=secret: HTTP 401'), 'http://h/xmltv.php?username=bob&password=*** HTTP 401');
    expect(redactUrl('see http://bob:secret@h/list'), 'see http://bob:***@h/list');
  });
}
