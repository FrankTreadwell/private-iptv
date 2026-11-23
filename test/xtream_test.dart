import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/gateway.dart';
import 'package:private_iptv/core/xtream.dart';

void main() {
  test('recognises get.php links', () {
    final x = Xtream.fromM3uUrl('http://p.example:8080/get.php?username=bob&password=s%26c&type=m3u_plus&output=ts')!;
    expect(x.base, 'http://p.example:8080');
    expect(x.user, 'bob');
    expect(x.pass, 's&c');
    expect(x.authUrl, 'http://p.example:8080/player_api.php?username=bob&password=s%26c');
    expect(x.streamsUrl, endsWith('&action=get_live_streams'));
    expect(Xtream.fromM3uUrl('http://p.example/list.m3u'), isNull);
    expect(Xtream.fromM3uUrl('http://p.example/get.php?username=bob'), isNull);
  });

  test('checkAuth', () {
    String ui(Map<String, Object?> m) => jsonEncode({'user_info': m, 'server_info': {}});
    expect(Xtream.checkAuth(ui({'auth': 1, 'status': 'Active'})), 'ts');
    expect(
        Xtream.checkAuth(ui({
          'auth': 1,
          'status': 'Active',
          'allowed_output_formats': ['m3u8']
        })),
        'm3u8');
    expect(() => Xtream.checkAuth(ui({'auth': 0})), throwsA(isA<StateError>()));
    expect(
        () => Xtream.checkAuth(jsonEncode({
              'user_info': {'auth': 0}
            })),
        throwsA(isA<StateError>()));
    expect(() => Xtream.checkAuth(ui({'auth': 1, 'status': 'Banned'})), throwsA(isA<StateError>()));
    expect(() => Xtream.checkAuth(ui({'auth': 1, 'status': 'Active', 'exp_date': '1000'})), throwsA(isA<StateError>()));
    expect(() => Xtream.checkAuth('<html>blocked</html>'), throwsA(isA<XtreamNotApi>()));
  });

  test('buildPlaylist maps streams, groups, order and guide ids', () {
    final x = Xtream('http://p:81', 'bob', 'p/w');
    final pl = x.buildPlaylist(
      jsonEncode([
        {'category_id': '3', 'category_name': 'News'},
      ]),
      jsonEncode([
        {'num': 2, 'name': 'CNN', 'stream_id': 22, 'category_id': '3', 'epg_channel_id': 'cnn.us', 'stream_icon': 'http://i/c.png'},
        {'num': 1, 'name': 'BBC One', 'stream_id': 11, 'category_id': '9', 'epg_channel_id': null},
        {'num': 3, 'name': 'no id'},
      ]),
      'ts',
    );
    expect(pl.channels.map((c) => c.name), ['BBC One', 'CNN']);
    expect(pl.channels[1].url, 'http://p:81/live/bob/p%2Fw/22.ts');
    expect(pl.channels[1].group, 'News');
    expect(pl.channels[1].epgKey, 'id:cnn.us');
    expect(pl.channels[0].epgKey, 'n:BBC One');
    expect(pl.channels[0].index, 0);
    expect(pl.epgUrls, ['http://p:81/xmltv.php?username=bob&password=p%2Fw']);
    expect(Gateway.isRoutable(pl.channels[0].url), isTrue);
  });

  test('provider error messages', () {
    expect('${ProviderHttpException(884)}', contains('Provider login'));
    expect('${ProviderHttpException(500)}', 'HTTP 500 from provider');
  });
}
