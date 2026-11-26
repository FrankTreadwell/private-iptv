import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/epg.dart';
import 'package:private_iptv/core/m3u.dart';
import 'package:private_iptv/core/sports.dart';

Map<String, dynamic> _team(String name, String short, String loc, String abbr) =>
    {'displayName': name, 'shortDisplayName': short, 'location': loc, 'abbreviation': abbr, 'color': '552583', 'logo': 'https://a/$abbr.png'};

String _scoreboard(DateTime start, {List<String> networks = const ['ESPN'], String state = 'pre'}) => jsonEncode({
      'events': [
        {
          'id': '1',
          'date': start.toUtc().toIso8601String(),
          'name': 'Los Angeles Lakers at Boston Celtics',
          'status': {
            'type': {'state': state, 'shortDetail': state == 'in' ? 'Q3 4:12' : 'Scheduled'}
          },
          'competitions': [
            {
              'broadcasts': [
                {'market': 'national', 'names': networks}
              ],
              'competitors': [
                {'homeAway': 'home', 'score': '88', 'team': _team('Boston Celtics', 'Celtics', 'Boston', 'BOS')},
                {'homeAway': 'away', 'score': '90', 'team': _team('Los Angeles Lakers', 'Lakers', 'Los Angeles', 'LAL')},
              ],
            }
          ],
        },
        {'id': 'bad'}, // skipped, not a crash
      ]
    });

const _nba = League('basketball/nba', 'NBA', 'Basketball');

void main() {
  test('parses a scoreboard', () {
    final start = DateTime.now().add(const Duration(hours: 1));
    final games = parseScoreboard(_scoreboard(start, state: 'in'), _nba);
    expect(games, hasLength(1));
    final g = games.single;
    expect(g.title, 'Lakers at Celtics');
    expect(g.state, GameState.live);
    expect(g.status, 'Q3 4:12');
    expect(g.home!.score, '88');
    expect(g.away!.color, 0x552583);
    expect(g.networks, ['ESPN']);
  });

  test('matches channels: guide, event names and networks; folds copies; favorites, then US/UK first', () async {
    final start = DateTime.now().add(const Duration(minutes: 30));
    final t = start.millisecondsSinceEpoch ~/ 1000;
    var i = 0;
    Channel ch(String name, [String id = '']) => Channel(index: i++, name: name, url: 'http://x/${i + 1}', tvgId: id);
    final caEspn = ch('CA: ESPN');
    final usEspn = ch('US| ESPN HD');
    final usEspnFhd = ch('US| ESPN FHD'); // same channel, folded away
    final replay = ch('US: ESPN Replay'); // not the live feed
    final sky = ch('UK: Sky Sports Main Event', 'sky');
    final event = ch('NBA 05: Lakers vs Celtics');
    final fav = ch('DE: Sport1', 'sport1');
    final other = ch('US: Cartoon Network', 'toon');
    final channels = [caEspn, usEspn, usEspnFhd, replay, sky, event, fav, other];
    final epg = Epg.fromJson(jsonEncode({
      'channels': [
        [
          [t - 300, t + 9000, 'NBA: Lakers v Celtics', '', 'Sports event|Basketball', 1]
        ],
        [
          [t, t + 7200, 'NBA Basketball', 'Los Angeles Lakers at Boston Celtics.', 'Sports event']
        ],
        [
          [t, t + 1800, 'Family Guy', ''],
        ],
      ],
      'map': {'id:sky': 0, 'id:sport1': 1, 'id:toon': 2},
      'programmes': 3,
    }));
    final games = parseScoreboard(_scoreboard(start), _nba);
    final day = DateTime.now();
    matchChannels(
      games,
      ChannelIndex(channels),
      GuideIndex(epg, channels, day.subtract(const Duration(hours: 12)), day.add(const Duration(hours: 12))),
      isFavorite: (c) => c == fav,
    );
    expect(games.single.channels.map((c) => c.name), [
      'DE: Sport1', // favorite
      'UK: Sky Sports Main Event', // US/UK, in the guide
      'US| ESPN HD', // US/UK, network
      'NBA 05: Lakers vs Celtics', // event channel
      'CA: ESPN', // network
    ]);

    // The Sports screen's path: same result, computed on a background isolate.
    final res = await matchInBackground(
      games,
      channelKeys(channels),
      {fav.favKey},
      epg,
      day.subtract(const Duration(hours: 12)).millisecondsSinceEpoch ~/ 1000,
      day.add(const Duration(hours: 12)).millisecondsSinceEpoch ~/ 1000,
    );
    expect(res.single.map((i) => channels[i]), games.single.channels);
  });

  test('loadGames works with a fetch that holds unsendable state (like the screen)', () async {
    final port = ReceivePort(); // can't cross isolates, like a State with timers
    addTearDown(port.close);
    final start = DateTime.now().add(const Duration(hours: 1));
    final games = await loadGames(DateTime.now(), (url) async {
      port.sendPort; // captured
      return url.contains('basketball/nba/') ? _scoreboard(start) : '{"events": []}';
    });
    expect(games.map((g) => g.title), ['Lakers at Celtics']);
  });

  test('loadGames reports the error when every league fails', () async {
    expect(loadGames(DateTime.now(), (_) async => throw StateError('VPN is down')), throwsStateError);
  });

  test('channel rank: favorites, then US/UK, then the rest', () {
    Channel ch(int i, String name) => Channel(index: i, name: name, url: 'http://x/$i');
    final other = ch(0, 'CA: TSN'), us = ch(1, 'US| ESPN'), uk = ch(2, 'UK | Sky Sports'), fav = ch(3, 'DE: Sky');
    final ordered = [other, us, uk, fav]..sort((a, b) => channelRank(a, (c) => c == fav).compareTo(channelRank(b, (c) => c == fav)));
    expect(ordered, [fav, us, uk, other]);
  });
}
