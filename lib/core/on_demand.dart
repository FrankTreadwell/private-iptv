import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'epg.dart' show redactUrl;
import 'm3u.dart';
import 'xtream.dart';

/// How much of one kind (movies or series) the provider offers.
class OnDemandCount {
  const OnDemandCount({this.categories, this.titles, this.error});

  /// null = unknown (see [error]), which is not the same as none.
  final int? categories, titles;
  final String? error;

  String describe(String kind) {
    final parts = [
      if (titles != null) '$titles title${titles == 1 ? '' : 's'}',
      if (categories != null) '$categories categor${categories == 1 ? 'y' : 'ies'}',
    ];
    if (parts.isEmpty) return '$kind: could not check (${error ?? 'unknown error'})';
    return '$kind: ${parts.join(' in ')}${error == null ? '' : ' (incomplete: $error)'}';
  }
}

/// Result of asking the provider what it has besides live TV.
class OnDemandReport {
  const OnDemandReport({required this.movies, required this.series, required this.fromApi});
  final OnDemandCount movies, series;

  /// false = counted from the links in a plain M3U playlist.
  final bool fromApi;
}

typedef OnDemandFetch = Future<Uint8List> Function(String url, Duration timeout);

/// Asks the Xtream API for its movie and series lists. [fetch] must go through
/// the VPN gateway. Login problems throw; a failing list is reported per kind.
Future<OnDemandReport> checkOnDemandApi(Xtream x, OnDemandFetch fetch) async {
  const short = Duration(seconds: 30), long = Duration(seconds: 90);
  Xtream.checkAuth(utf8.decode(await fetch(x.authUrl, short), allowMalformed: true));

  Future<OnDemandCount> kind(String categoriesUrl, String titlesUrl, String idKey) async {
    String? error;
    Future<int?> count(String url, String key, Duration timeout) async {
      try {
        final n = await _countInIsolate(await fetch(url, timeout), key);
        if (n == null) error ??= 'unexpected answer from provider';
        return n;
      } catch (e) {
        error ??= redactUrl('$e');
        return null;
      }
    }

    final categories = await count(categoriesUrl, 'category_id', short);
    final titles = await count(titlesUrl, idKey, long);
    return OnDemandCount(categories: categories, titles: titles, error: error);
  }

  final movies = await kind(x.vodCategoriesUrl, x.vodStreamsUrl, 'stream_id');
  final series = await kind(x.seriesCategoriesUrl, x.seriesUrl, 'series_id');
  return OnDemandReport(movies: movies, series: series, fromApi: true);
}

// Top level so the isolate closure captures only its two arguments. Movie
// lists can be tens of MB.
Future<int?> _countInIsolate(Uint8List body, String idKey) =>
    Isolate.run(() => Xtream.countItems(utf8.decode(body, allowMalformed: true), idKey));

final _videoFile = RegExp(r'\.(mp4|mkv|avi|mov|m4v)$', caseSensitive: false);

/// For plain M3U playlists: on-demand entries, recognised by their links.
/// Episodes are counted one by one, as an M3U lists them.
OnDemandReport countOnDemandInPlaylist(Playlist p) {
  var movies = 0, series = 0;
  for (final c in p.channels) {
    final path = Uri.tryParse(c.url)?.path ?? '';
    if (path.contains('/series/')) {
      series++;
    } else if (path.contains('/movie/') || _videoFile.hasMatch(path)) {
      movies++;
    }
  }
  return OnDemandReport(movies: OnDemandCount(titles: movies), series: OnDemandCount(titles: series), fromApi: false);
}
