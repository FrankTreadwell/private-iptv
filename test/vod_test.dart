import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/xtream.dart';
import 'package:private_iptv/ui/vod_player.dart';

void main() {
  test('episode titles without the show and the number', () {
    String title(String t) => VodDetails.series(jsonEncode({
          'episodes': {
            '1': [
              {'id': 1, 'episode_num': 7, 'title': t}
            ]
          }
        })).seasons[1]!.single.title;
    expect(title('P+ - Frasier (2023) - S01E01 - The Good Father'), 'The Good Father');
    expect(title('EN - Lost - S01E07'), 'Episode 7');
    expect(title('Pilot'), 'Pilot');
    expect(title('Apollo - S.O.S.'), 'Apollo - S.O.S.');
  });

  VodCatalog catalog(List<List<Object>> items) => VodCatalog.decode(
      VodKind.movie,
      jsonEncode({
        'categories': [
          ['7', 'Action'],
          ['8', 'Kids'],
        ],
        'items': items,
      }));

  test('decodes the Go core\'s list', () {
    final c = catalog([
      ['1', 'Heat', [0, 1], 'http://i/h.jpg', 1995, 8.3, 100, 'mkv'],
      ['2', 'Up', [1], '', 0, 0, 200, 'mp4'],
      ['3', 'Lost', <int>[], '', 0, 7, 0, ''],
    ]);
    expect(c.categories, ['Action', 'Kids']);
    expect(c.inCategory(1).map((i) => i.name), ['Heat', 'Up']);
    expect(c.recent.map((i) => i.name), ['Up', 'Heat']);
    expect(c.items.first.rating, 8.3);
    expect(() => VodCatalog.decode(VodKind.movie, '{"error":"nope"}'), throwsA(isA<VodException>()));
  });

  test('search ignores accents and punctuation and ranks the best first', () {
    var id = 0;
    final c = catalog([
      for (final n in ['The Spider-Man Story', 'Amélie', "Ocean's Eleven", 'Spider-Man (2002)', 'Outspider man', 'Мастер'])
        ['${id++}', n, <int>[], '', 0, 0, 0, 'mp4'],
    ]);
    List<String> find(String q) => c.search(q).map((i) => i.name).toList();
    expect(find('spider man'), ['Spider-Man (2002)', 'The Spider-Man Story', 'Outspider man']);
    expect(find('man SPIDER'), hasLength(3));
    expect(find('amelie'), ['Amélie']);
    expect(find('oceans eleven'), ["Ocean's Eleven"]);
    expect(find('мастер'), ['Мастер']);
    expect(find('zzz'), isEmpty);
  });

  test('searching 100,000 titles is quick enough to do while typing', () {
    final c = VodCatalog(VodKind.movie, const [], [
      for (var i = 0; i < 100000; i++) VodItem(kind: VodKind.movie, id: '$i', name: 'Some Movie Title $i (2019)'),
    ]);
    final w = Stopwatch()..start();
    expect(c.search('title 99999'), hasLength(1));
    expect(w.elapsedMilliseconds, lessThan(1000));
  });

  test('movie details, also when the provider knows nothing', () {
    final d = VodDetails.movie(jsonEncode({
      'info': {'plot': 'A heist.', 'cast': 'Pacino', 'releasedate': '1995-12-15', 'rating': '8.3', 'duration': '02:50:00'},
      'movie_data': {'stream_id': 1, 'container_extension': 'mkv'},
    }));
    expect((d.plot, d.cast, d.year, d.rating, d.duration, d.ext), ('A heist.', 'Pacino', 1995, 8.3, const Duration(hours: 2, minutes: 50), 'mkv'));
    final none = VodDetails.movie('{"info":[],"movie_data":{"container_extension":"mp4"}}');
    expect((none.plot, none.ext), ('', 'mp4'));
    expect(() => VodDetails.movie('<html>'), throwsA(isA<VodException>()));
  });

  test('series episodes, keyed by season or as a list', () {
    ep(Object id, Object n, [int? season]) => {'id': id, 'episode_num': n, 'title': 'Ep $n', 'container_extension': 'mp4', if (season != null) 'season': season, 'info': []};
    final d = VodDetails.series(jsonEncode({
      'info': {'plot': 'Time.'},
      'episodes': {
        '0': [ep(9, 1)],
        '2': [ep('5', '2'), ep(4, 1)],
        '1': [ep(1, 1)],
      },
    }));
    expect(d.seasons.keys, [1, 2, 0]); // specials last
    expect(d.seasons[2]!.map((e) => e.id), ['4', '5']);
    final l = VodDetails.series(jsonEncode({
      'episodes': [
        [ep(1, 1, 1)],
        [ep(2, 1, 2)],
      ],
    }));
    expect(l.seasons.keys, [1, 2]);
    expect(VodDetails.series('{"episodes":[]}').seasons, isEmpty);
  });

  test('stream links are built from the current login', () {
    final x = Xtream.of(Settings(source: PlaylistSource.login, iptvServer: 'p:81', iptvUser: 'bob', iptvPass: 'p/w'))!;
    expect(x.movieUrl('5', 'mkv'), 'http://p:81/movie/bob/p%2Fw/5.mkv');
    expect(x.episodeUrl('6', ''), 'http://p:81/series/bob/p%2Fw/6.mp4');
    expect(Xtream.of(Settings(playlistUrl: 'http://p/list.m3u')), isNull);
    expect(Xtream.of(Settings(source: PlaylistSource.login)), isNull);
    expect(Xtream.of(Settings(playlistUrl: 'http://p/get.php?username=u&password=w'))?.user, 'u');
  });

  test('small helpers', () {
    expect(posterUrl('https://image.tmdb.org/t/p/w600_and_h900_bestv2/a.jpg'), 'https://image.tmdb.org/t/p/w342/a.jpg');
    expect(posterUrl('http://p/t/p/x/a.jpg'), 'http://p/t/p/x/a.jpg');
    expect(clock(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');
    expect(clock(const Duration(minutes: 4, seconds: 5)), '4:05');
    // A dropped connection is not the end of the film.
    expect(VodPlayer.endedEarly(const Duration(minutes: 30), const Duration(minutes: 100)), isTrue);
    expect(VodPlayer.endedEarly(const Duration(minutes: 99), const Duration(minutes: 100)), isFalse);
  });
}
