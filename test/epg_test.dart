import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/epg.dart';
import 'package:private_iptv/core/m3u.dart';

void main() {
  test('M3U header guide URLs and EPG keys', () {
    final pl = parseM3u('#EXTM3U url-tvg="http://a/epg.xml.gz,http://b/epg.xml" x-tvg-url="http://a/epg.xml.gz"\n'
        '#EXTINF:-1 tvg-id="bbc1.uk",BBC One\nhttp://x/1\n'
        '#EXTINF:-1 tvg-name="CNN HD",CNN\nhttp://x/2\n');
    expect(pl.epgUrls, ['http://a/epg.xml.gz', 'http://b/epg.xml']);
    expect(pl.channels[0].epgKey, 'id:bbc1.uk');
    expect(pl.channels[1].epgKey, 'n:CNN HD');
    final req = jsonDecode(Epg.buildRequest(pl.epgUrls, pl.channels)) as Map<String, dynamic>;
    expect((req['channels'] as List).length, 2);
  });

  test('nowNext and range', () {
    final ch = Channel(index: 0, name: 'BBC One', url: 'http://x', tvgId: 'bbc1');
    final raw = jsonEncode({
      'channels': [
        [
          [100, 200, 'A', ''],
          [200, 300, 'B', 'desc'],
          [400, 500, 'C', ''],
        ]
      ],
      'map': {'id:bbc1': 0},
      'programmes': 3,
      'sources': [
        {'url': 'http://e', 'ok': true, 'channels': 1, 'programmes': 3}
      ],
    });
    final epg = Epg.fromJson(raw);
    var (cur, next) = epg.nowNext(ch, 150);
    expect(cur!.title, 'A');
    expect(next!.title, 'B');
    (cur, next) = epg.nowNext(ch, 350); // gap between B and C
    expect(cur, isNull);
    expect(next!.title, 'C');
    (cur, next) = epg.nowNext(ch, 600);
    expect(cur, isNull);
    expect(next, isNull);
    expect(epg.range(ch, 250, 450).map((p) => p.title), ['B', 'C']);
    expect(epg.nowNext(Channel(index: 1, name: 'x', url: 'http://y'), 150), (null, null));
  });

  test('splitUrls', () {
    expect(splitUrls(' http://a/x.xml\nhttps://b/y.gz , ftp://no '), ['http://a/x.xml', 'https://b/y.gz']);
  });
}
