import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/epg.dart';
import 'package:private_iptv/core/gateway.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/core/tmdb.dart';
import 'package:private_iptv/core/vod_genres.dart';
import 'package:private_iptv/core/vpn_core.dart';

void main() {
  final app = AppController.instance;
  final tmdb = TmdbGenres.instance;
  final key = 'ab' * 16;
  final asked = <int>[];
  late Directory dir;

  Uint8List movie(String lang) => utf8.encode(jsonEncode({
        'original_language': lang,
        'genres': [
          {'id': 18, 'name': 'Drama'}
        ],
      }));
  int idOf(String url) => int.parse(Uri.parse(url).pathSegments.last);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tmdb');
    asked.clear();
    tmdb
      ..clear()
      ..file = File('${dir.path}/g.json')
      ..pace = Duration.zero
      ..retryDelay = Duration.zero
      ..fetch = (url) async {
        asked.add(idOf(url));
        return movie('en');
      };
    app
      ..settings = (Settings()..tmdbKey = key)
      ..gateway = const Gateway(1, 't')
      ..vpn = const VpnStatus(state: 'connected', healthy: true);
  });
  tearDown(() async {
    app
      ..settings = Settings()
      ..gateway = null
      ..vpn = VpnStatus.disconnected;
    tmdb
      ..clear()
      ..file = null;
    await dir.delete(recursive: true);
  });
  Future<void> done() async {
    for (var i = 0; i < 500 && tmdb.running; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(tmdb.running, isFalse);
  }

  test('asks once per movie, saves, and shares the result', () async {
    String? sent;
    tmdb.publishTo((j) => sent = j);
    tmdb.want([3, 1, 3, 0, 2]);
    await done();
    expect(asked, [3, 1, 2]);
    expect(TmdbGenres.decode(sent!).keys, unorderedEquals([1, 2, 3]));
    tmdb.want([1, 2]);
    expect(tmdb.running, isFalse);

    tmdb.clear(); // app restarted
    await tmdb.load();
    expect(tmdb.known[3]!.genres, [18]);
    expect(tmdb.known[3]!.language, 'en');
    expect(await File('${dir.path}/g.json').readAsString(), isNot(contains(key)));
  });

  test('never asks without a key or while the VPN is down, and continues later', () async {
    app.settings.tmdbKey = '';
    tmdb.want([1]);
    expect(tmdb.running, isFalse);
    app.settings.tmdbKey = key;
    app.vpn = VpnStatus.disconnected;
    tmdb.resume();
    expect(tmdb.running, isFalse);
    expect(asked, isEmpty);
    app.vpn = const VpnStatus(state: 'connected', healthy: true);
    tmdb.resume();
    await done();
    expect(asked, [1]);
  });

  test('the real fetch refuses without the tunnel', () {
    app.gateway = null;
    expect(() => tmdb.realFetch('https://api.themoviedb.org/3/movie/1'), throwsStateError);
  });

  test('a refused key stops everything until it changes', () async {
    tmdb.fetch = (url) async {
      asked.add(idOf(url));
      throw ProviderHttpException(401);
    };
    tmdb.want(List.generate(50, (i) => i + 1));
    await done();
    expect(asked.length, lessThanOrEqualTo(5));
    expect(tmdb.error, contains('refused the key'));
    expect(tmdb.waiting, 50);
    tmdb.fetch = (_) async => movie('en');
    tmdb.resume();
    expect(tmdb.running, isFalse);
    app.settings.tmdbKey = 'cd' * 16;
    tmdb.resume();
    await done();
    expect(tmdb.known, hasLength(50));
    expect(tmdb.error, isNull);
  });

  test('unknown movies are remembered, busy answers are repeated', () async {
    var busy = 3;
    tmdb.fetch = (url) async {
      if (idOf(url) == 7) throw ProviderHttpException(404);
      if (busy-- > 0) throw ProviderHttpException(429);
      return movie('en');
    };
    tmdb.want([7, 8, 9]);
    await done();
    expect(tmdb.known.keys, unorderedEquals([7, 8, 9]));
    expect(tmdb.known[7]!.genres, isEmpty);
    expect(tmdb.error, isNull);
  });

  test('dates and ratings: shows too, and earlier answers are asked again', () async {
    final today = DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    tmdb.known = TmdbGenres.decode(jsonEncode({
      'v': 1,
      'movies': {
        '5': [today, 'en', [18]]
      }
    }));
    final urls = <String>[];
    tmdb.fetch = (url) async {
      urls.add(Uri.parse(url).path);
      final tv = url.contains('/tv/');
      return utf8.encode(jsonEncode({'original_language': 'en', 'genres': [], tv ? 'first_air_date' : 'release_date': tv ? '2011-04-17' : '', 'vote_average': 8.4, 'vote_count': 12}));
    };
    tmdb.want([5, -5]);
    await done();
    expect(urls, ['/3/movie/5', '/3/tv/5']);
    tmdb.want([5, -5]);
    expect(tmdb.running, isFalse, reason: 'no date is an answer too');
    final back = TmdbGenres.decode(TmdbGenres.encode(tmdb.known));
    expect((back[5]!.released, back[-5]!.released, back[-5]!.rating, back[-5]!.votes), (0, 20110417, 8.4, 12));
  });

  test('new releases are refreshed every two weeks, the rest after five months', () async {
    final now = DateTime.now(), today = now.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    int date(int daysAgo) {
      final d = now.subtract(Duration(days: daysAgo));
      return d.year * 10000 + d.month * 100 + d.day;
    }

    TmdbMovie m(int askedAgo, int released) => TmdbMovie(const [18], 'en', today - askedAgo, released: released);
    tmdb.known = {
      1: m(13, date(30)),
      2: m(14, date(30)),
      3: m(14, date(-60)), // not out yet
      4: m(100, date(400)),
      5: m(150, date(400)),
      6: m(100, 0), // no date
    };
    tmdb.want([1, 2, 3, 4, 5, 6]);
    await done();
    expect(asked, [2, 3, 5]);
  });

  test('a phone/TV adds the changes to its own copy and keeps it', () async {
    final docs = <Map<String, dynamic>>[];
    tmdb.publishTo((j) => docs.add(jsonDecode(j) as Map<String, dynamic>));
    tmdb.want([1, 2]);
    await done();
    tmdb.want([3]);
    await done();
    final [first, second] = docs;
    expect(second['base'], first['base']);
    expect(second['ver'], greaterThan(first['ver'] as int));
    int rev(String id) => ((second['movies'] as Map)[id] as List).last as int;
    expect([rev('1'), rev('2'), rev('3')], [first['ver'], first['ver'], second['ver']], reason: 'only 3 is news');

    // The device: everything first, then what changed.
    final pcFile = tmdb.file!;
    tmdb
      ..clear()
      ..file = File('${dir.path}/device.json');
    await tmdb.receive(jsonEncode({...first, 'delta': false}));
    final change = {...second, 'delta': true, 'movies': {'3': (second['movies'] as Map)['3']}};
    await tmdb.receive(jsonEncode(change));
    expect(tmdb.known.keys, unorderedEquals([1, 2, 3]));

    tmdb.clear(); // restarted
    await tmdb.load();
    expect(tmdb.known.keys, unorderedEquals([1, 2, 3]));
    expect((tmdb.base, tmdb.version), (second['base'], second['ver']), reason: 'it can ask for changes since then');
    await expectLater(tmdb.receive(jsonEncode({...change, 'base': 'other'})), throwsStateError);
    await tmdb.receive(jsonEncode({...first, 'base': 'other', 'delta': false}));
    expect(tmdb.known.keys, unorderedEquals([1, 2]), reason: 'another PC: start over');

    // The PC after a restart offers the same version, so nothing is sent.
    tmdb
      ..clear()
      ..file = pcFile;
    await tmdb.load();
    expect(docs.last['ver'], second['ver']);
  });

  test('a file from before versions gets one', () async {
    final today = DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    await tmdb.file!.writeAsString(jsonEncode({
      'v': 1,
      'movies': {
        '5': [today, 'en', [18]]
      }
    }));
    final docs = <Map<String, dynamic>>[];
    tmdb.publishTo((j) => docs.add(jsonDecode(j) as Map<String, dynamic>));
    await tmdb.load();
    expect(docs.single['base'], isNotEmpty);
    expect(docs.single['ver'], greaterThan(0));
    expect(jsonDecode(await tmdb.file!.readAsString()), docs.single);
    expect(tmdb.known[5]!.released, isNull, reason: 'still to be asked again');
  });

  test('old answers are dropped after six months', () {
    final today = DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    final j = jsonEncode({
      'v': 1,
      'movies': {
        '1': [today - 200, 'en', [18]],
        '2': [today - 10, 'en', [18]],
      }
    });
    expect(TmdbGenres.decode(j).keys, [2]);
  });

  test('the key stays on the PC and out of messages', () {
    final s = Settings()..tmdbKey = key;
    expect(jsonEncode(s.toSyncPayload()), isNot(contains(key)));
    expect((Settings()..copyDeviceLocalFrom(s)).tmdbKey, key);
    expect(redactUrl('failed: https://api.themoviedb.org/3/movie/1?api_key=$key'), isNot(contains(key)));
  });
}
