import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/gateway.dart';
import 'package:private_iptv/core/m3u.dart';
import 'package:private_iptv/core/on_demand.dart';
import 'package:private_iptv/core/xtream.dart';

void main() {
  final x = Xtream('http://p:81', 'bob', 'secret');
  final auth = {
    'user_info': {'auth': 1, 'status': 'Active'}
  };

  Future<OnDemandReport> check(Map<String, Object?> answers) => checkOnDemandApi(x, (url, _) async {
        final a = answers[Uri.parse(url).queryParameters['action'] ?? 'auth'];
        if (a is Exception) throw a;
        return Uint8List.fromList(utf8.encode(a is String ? a : jsonEncode(a)));
      });

  test('counts movies and series', () async {
    final r = await check({
      'auth': auth,
      'get_vod_categories': [{'category_id': '1'}],
      'get_vod_streams': [{'stream_id': 1}, {'stream_id': 2}],
      'get_series_categories': [{'category_id': '1'}, {'category_id': '2'}],
      'get_series': {'0': {'series_id': 5}},
    });
    expect(r.fromApi, isTrue);
    expect(r.movies.describe('Movies'), 'Movies: 2 titles in 1 category');
    expect(r.series.describe('TV shows'), 'TV shows: 1 title in 2 categories');
  });

  test('a failed list is reported as unknown, not as none', () async {
    final r = await check({
      'auth': auth,
      'get_vod_categories': [{'category_id': '1'}],
      'get_vod_streams': ProviderHttpException(500),
      'get_series_categories': auth,
      'get_series': '<html>',
    });
    expect(r.movies.titles, isNull);
    expect(r.movies.describe('Movies'), 'Movies: 1 category (incomplete: HTTP 500 from provider)');
    expect(r.series.describe('TV shows'), startsWith('TV shows: could not check'));
  });

  test('empty lists mean none; errors never show the password', () async {
    final r = await check({
      'auth': auth,
      'get_vod_categories': <Object>[],
      'get_vod_streams': <Object>[],
      'get_series_categories': Exception('failed: ${x.seriesUrl}'),
      'get_series': Exception('failed'),
    });
    expect(r.movies.describe('Movies'), 'Movies: 0 titles in 0 categories');
    expect(r.series.error, isNot(contains('secret')));
  });

  test('a rejected login throws', () {
    expect(check({'auth': {'user_info': {'auth': 0}}}), throwsStateError);
  });

  test('counts on-demand links in a plain M3U', () {
    var i = 0;
    Channel c(String url) => Channel(index: i++, name: 'n$i', url: url);
    final r = countOnDemandInPlaylist(Playlist([
      c('http://p/live/u/p/1.ts'),
      c('http://p/movie/u/p/2.mkv'),
      c('http://p/files/film.mp4?t=1'),
      c('http://p/series/u/p/3.mp4'),
    ]));
    expect(r.fromApi, isFalse);
    expect(r.movies.titles, 2);
    expect(r.series.titles, 1);
  });
}
