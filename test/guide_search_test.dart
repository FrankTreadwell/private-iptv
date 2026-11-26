import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/epg.dart';
import 'package:private_iptv/core/m3u.dart';

void main() {
  test('searchGuide: title matches, copies folded, on now first, ended skipped', () async {
    final now = DateTime(2026, 11, 24, 20);
    final t = now.millisecondsSinceEpoch ~/ 1000;
    var i = 0;
    Channel ch(String name, String id) => Channel(index: i++, name: name, url: 'http://x/$i', tvgId: id);
    final espn = ch('US| ESPN HD', 'espn');
    final espnFhd = ch('US| ESPN FHD', 'espn2'); // another guide id, same programmes
    final espnSame = ch('US: ESPN backup', 'espn'); // same guide id
    final fox = ch('US: FOX', 'fox');
    final epg = Epg.fromJson(jsonEncode({
      'channels': [
        [
          [t - 7200, t - 3600, 'NBA Basketball', ''], // ended
          [t + 3600, t + 7200, 'NBA Basketball', ''],
        ],
        [
          [t + 3600, t + 7200, 'NBA Basketball', ''],
        ],
        [
          [t - 600, t + 3000, 'NBA Basketball: Lakers at Celtics', ''],
          [t + 86400, t + 90000, 'The Simpsons', ''],
        ],
      ],
      'map': {'id:espn': 0, 'id:espn2': 1, 'id:fox': 2},
      'programmes': 5,
    }));
    final hits = searchGuide(epg, [espn, espnFhd, espnSame, fox], 'nba', t);
    expect(hits.map((h) => (h.channel.name, h.programme.title)), [
      ('US: FOX', 'NBA Basketball: Lakers at Celtics'), // on now
      ('US| ESPN HD', 'NBA Basketball'),
    ]);
    expect(whenLabel(hits.first.programme, now), startsWith('On now · '));
    expect(searchGuide(epg, [fox], 'SIMPSONS', t).single.programme.title, 'The Simpsons');
    expect(whenLabel(searchGuide(epg, [fox], 'simpsons', t).single.programme, now), startsWith('Wed '));
    expect(searchGuide(epg, [fox], '', t), isEmpty);

    // Sliced version (used while typing): same hits; cancellable.
    final chans = [espn, espnFhd, espnSame, fox];
    final async = await searchGuideAsync(epg, chans, 'nba', t);
    expect(async!.map((h) => (h.channel, h.programme)), hits.map((h) => (h.channel, h.programme)));
    final many = [for (var k = 0; k < 5000; k++) Channel(index: k, name: 'C$k', url: 'http://x/$k', tvgId: 'fox')];
    var cancel = false;
    final f = searchGuideAsync(epg, [...many, ...chans], 'nba', t, cancelled: () => cancel);
    cancel = true;
    expect(await f, anyOf(isNull, isNotEmpty)); // stops early unless it finished in one slice
  });

  test('Epg picks out sports-like listings when built', () {
    final epg = Epg.fromJson(jsonEncode({
      'channels': [
        [
          [0, 10, 'Lakers at Celtics', ''],
          [10, 20, 'News', ''],
          [20, 30, 'Match', '', 'Sports'],
        ],
        [
          [0, 10, 'Cartoons', ''],
        ],
      ],
      'map': {'id:a': 0, 'id:b': 1},
      'programmes': 4,
    }));
    expect(epg.sporty[0].map((p) => p.title), ['Lakers at Celtics', 'Match']);
    expect(epg.sporty[1], isEmpty);
  });
}
