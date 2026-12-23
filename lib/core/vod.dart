import 'dart:convert';

import 'vod_genres.dart';

/// On-demand titles from an Xtream provider. Everything here is pure (no I/O).
/// Nothing holds a URL with the login in it: stream URLs are built when a
/// title is played (see [VodPlayable]).
enum VodKind {
  movie,
  series;

  String get title => this == movie ? 'Movies' : 'TV Shows';
  String get noun => this == movie ? 'movies' : 'shows';
}

class VodItem {
  VodItem({
    required this.kind,
    required this.id,
    required this.name,
    this.categories = const [],
    this.poster = '',
    this.year = 0,
    this.rating = 0,
    this.added = 0,
    this.ext = '',
    this.tmdb = 0,
    this.genreText = '',
    this.genres = 0,
    String? searchKey,
  }) : searchKey = searchKey ?? foldTitle(name);

  final VodKind kind;
  final String id, name, poster, ext;

  /// Indexes into [VodCatalog.categories].
  final List<int> categories;
  final int year; // 0 = unknown
  final double rating; // out of 10, 0 = unknown
  final int added; // unix seconds, 0 = unknown
  final int tmdb; // its number at themoviedb.org, 0 = unknown

  /// What the provider says (shows only), and the [VodGenre] bits made of it.
  /// 0 = not sorted by genre: it stays in its provider category.
  final String genreText;
  final int genres;

  /// [name] prepared for searching (see [foldTitle]).
  final String searchKey;

  VodItem inCategories(List<int> categories) => _copy(categories, genres);
  VodItem withGenres(int genres) => _copy(categories, genres);

  VodItem _copy(List<int> categories, int genres) => VodItem(
      kind: kind, id: id, name: name, categories: categories, poster: poster, year: year, rating: rating, added: added, ext: ext, //
      tmdb: tmdb, genreText: genreText, genres: genres, searchKey: searchKey);
}

class VodCatalog {
  VodCatalog(this.kind, this.categories, this.items, {List<int>? listed}) {
    for (final it in items) {
      for (var g = it.genres, i = 0; g != 0; g >>= 1, i++) {
        if (g & 1 != 0) (_byGenre[VodGenre.values[i]] ??= []).add(it);
      }
      for (final c in it.categories) {
        if (c >= 0 && c < categories.length) (_byCategory[c] ??= []).add(it);
      }
    }
    recent = ([for (final it in items) if (it.added > 0) it]..sort((a, b) => b.added.compareTo(a.added))).take(maxRecent).toList();
    this.listed = [
      for (final c in listed ?? [for (var i = 0; i < categories.length; i++) i])
        if (inCategory(c).isNotEmpty) c,
    ];
  }

  VodCatalog withItems(List<VodItem> items) => VodCatalog(kind, categories, items, listed: listed);

  static const maxRecent = 300;

  final VodKind kind;
  final List<String> categories;
  final List<VodItem> items;
  final _byCategory = <int, List<VodItem>>{};
  final _byGenre = <VodGenre, List<VodItem>>{};

  /// The provider categories to offer, besides the genres.
  late final List<int> listed;
  List<VodGenre> get genres => [for (final g in VodGenre.values) if (_byGenre[g] != null) g];
  List<VodItem> inGenre(VodGenre g) => _byGenre[g] ?? const [];

  /// Newest additions first.
  late final List<VodItem> recent;

  List<VodItem> inCategory(int c) => _byCategory[c] ?? const [];

  /// Decodes what the Go core returns (native/vpn/vod.go). Run it in an
  /// isolate: there can be 50,000+ titles.
  factory VodCatalog.decode(VodKind kind, String json) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    if (j['error'] != null) throw VodException('${j['error']}');
    return VodCatalog(
      kind,
      [for (final c in j['categories'] as List) (c as List)[1] as String],
      [
        for (final e in (j['items'] as List? ?? const []).cast<List<dynamic>>())
          VodItem(
            kind: kind,
            id: e[0] as String,
            name: e[1] as String,
            categories: (e[2] as List).cast<int>().toList(growable: false),
            poster: e[3] as String,
            year: e[4] as int,
            rating: (e[5] as num).toDouble(),
            added: e[6] as int,
            ext: e[7] as String,
            tmdb: e.length > 8 ? e[8] as int : 0,
            genreText: e.length > 9 ? e[9] as String : '',
          ),
      ],
    );
  }

  /// Titles containing every word of [query], best matches first: titles
  /// that start with it, then those where it starts a word, then the rest.
  List<VodItem> search(String query) {
    final q = foldTitle(query);
    if (q.isEmpty) return items;
    final words = q.split(' ');
    final starts = <VodItem>[], word = <VodItem>[], rest = <VodItem>[];
    for (final it in items) {
      final k = it.searchKey;
      if (!words.every(k.contains)) continue;
      (k.startsWith(q) ? starts : k.contains(' $q') ? word : rest).add(it);
    }
    return [...starts, ...word, ...rest];
  }
}

class VodException implements Exception {
  const VodException(this.message);
  final String message;

  @override
  String toString() => message;
}

const _folds = {
  'a': 'àáâãäåāăą', 'c': 'çćĉċč', 'd': 'ďđð', 'e': 'èéêëēĕėęě', 'g': 'ĝğġģ', 'h': 'ĥħ', 'i': 'ìíîïĩīĭįı', //
  'j': 'ĵ', 'k': 'ķ', 'l': 'ĺļľŀł', 'n': 'ñńņňŉ', 'o': 'òóôõöøōŏő', 'r': 'ŕŗř', 's': 'śŝşšș', 't': 'ţťŧț', //
  'u': 'ùúûüũūŭůűų', 'w': 'ŵ', 'y': 'ýÿŷ', 'z': 'źżž', 'ae': 'æ', 'oe': 'œ', 'ss': 'ß', 'th': 'þ',
};
final _foldOf = {for (final e in _folds.entries) for (final r in e.value.runes) r: e.key};
final _letterOrDigit = RegExp(r'[\p{L}\p{N}\p{M}]', unicode: true);

/// Lower case, accents removed, apostrophes dropped, other punctuation turned
/// into single spaces: "Amélie: L'Été" -> "amelie lete".
String foldTitle(String s) {
  final out = StringBuffer();
  var space = false;
  void put(String x) {
    if (space && out.isNotEmpty) out.write(' ');
    space = false;
    out.write(x);
  }

  for (final r in s.toLowerCase().runes) {
    if (r >= 0x61 && r <= 0x7a || r >= 0x30 && r <= 0x39) {
      put(String.fromCharCode(r));
    } else if (r == 0x27 || r == 0x2019 || r >= 0x300 && r <= 0x36f) {
      continue; // apostrophes, combining accents
    } else if (r < 0x80) {
      space = true;
    } else if (_foldOf[r] case final f?) {
      put(f);
    } else {
      final c = String.fromCharCode(r);
      _letterOrDigit.hasMatch(c) ? put(c) : space = true;
    }
  }
  return out.toString();
}

/// The poster in a size that suits the grid: TMDB links usually ask for a
/// much larger picture than is ever shown.
String posterUrl(String url, {int width = 342}) => url.startsWith(RegExp(r'https?://image\.tmdb\.org/'))
    ? url.replaceFirst(RegExp(r'/t/p/[^/]+/'), '/t/p/w$width/')
    : url;

class VodEpisode {
  const VodEpisode({required this.id, required this.season, required this.number, required this.title, this.ext = '', this.plot = '', this.duration});
  final String id, title, ext, plot;
  final int season, number;
  final Duration? duration;

  String get code => 'S$season E$number';
}

class VodDetails {
  const VodDetails({
    this.plot = '',
    this.cast = '',
    this.director = '',
    this.genre = '',
    this.poster = '',
    this.year = 0,
    this.rating = 0,
    this.duration,
    this.ext = '',
    this.seasons = const {},
  });

  final String plot, cast, director, genre, poster, ext;
  final int year;
  final double rating;
  final Duration? duration;

  /// Season number -> its episodes in order (series only).
  final Map<int, List<VodEpisode>> seasons;

  static String _s(Object? v) => v is String ? v.trim() : (v is num ? '$v' : '');
  static String _first(Iterable<Object?> vs) => vs.map(_s).firstWhere((s) => s.isNotEmpty, orElse: () => '');
  static Map<dynamic, dynamic> _m(Object? v) => v is Map ? v : const {};

  static int _year(Object? date) {
    final y = RegExp(r'^\d{4}').firstMatch(_s(date))?.group(0);
    return y == null ? 0 : int.parse(y);
  }

  static double _rating(Object? v) {
    final r = double.tryParse(_s(v)) ?? 0;
    return r > 0 && r <= 10 ? r : 0;
  }

  static Duration? _duration(Map<dynamic, dynamic> info) {
    final secs = int.tryParse(_s(info['duration_secs'])) ?? 0;
    if (secs > 0) return Duration(seconds: secs);
    final p = _s(info['duration']).split(':').map(int.tryParse).toList();
    if (p.length != 3 || p.contains(null)) return null;
    final d = Duration(hours: p[0]!, minutes: p[1]!, seconds: p[2]!);
    return d > Duration.zero ? d : null;
  }

  static VodDetails _from(Map<dynamic, dynamic> info, {String ext = '', Map<int, List<VodEpisode>> seasons = const {}}) => VodDetails(
        plot: _first([info['plot'], info['description']]),
        cast: _first([info['cast'], info['actors']]),
        director: _s(info['director']),
        genre: _s(info['genre']),
        poster: _first([info['movie_image'], info['cover_big'], info['cover']]),
        year: [info['releasedate'], info['releaseDate'], info['release_date'], info['year']].map(_year).firstWhere((y) => y > 0, orElse: () => 0),
        rating: _rating(info['rating']),
        duration: _duration(info),
        ext: ext,
        seasons: seasons,
      );

  static Map<dynamic, dynamic> _decode(String body) {
    final Object? j;
    try {
      j = jsonDecode(body);
    } catch (_) {
      throw const VodException('The provider sent no details for this title.');
    }
    if (j is! Map) throw const VodException('The provider sent no details for this title.');
    return j;
  }

  /// get_vod_info. "info" is an empty list when the provider knows nothing.
  static VodDetails movie(String body) {
    final j = _decode(body);
    return _from(_m(j['info']), ext: _s(_m(j['movie_data'])['container_extension']));
  }

  /// get_series_info. Episodes come as {"1": [...]} or as a list of lists.
  static VodDetails series(String body) {
    final j = _decode(body);
    final raw = j['episodes'];
    final groups = raw is Map ? raw.entries.map((e) => (_s(e.key), e.value)) : (raw is List ? raw.map((v) => ('', v)) : const <(String, Object?)>[]);
    final seasons = <int, List<VodEpisode>>{};
    for (final (key, list) in groups) {
      final eps = list is List ? list : (list is Map ? list.values : const <Object?>[]);
      for (final e in eps) {
        if (e is! Map || _s(e['id']).isEmpty) continue;
        final info = _m(e['info']);
        final season = int.tryParse(key) ?? int.tryParse(_s(e['season'])) ?? 1;
        final list = seasons[season] ??= [];
        final n = int.tryParse(_s(e['episode_num'])) ?? list.length + 1;
        final title = _s(e['title']);
        list.add(VodEpisode(
          id: _s(e['id']),
          season: season,
          number: n,
          title: title.isEmpty ? 'Episode $n' : title,
          ext: _s(e['container_extension']),
          plot: _first([info['plot'], info['overview']]),
          duration: _duration(info),
        ));
      }
    }
    for (final l in seasons.values) {
      l.sort((a, b) => a.number.compareTo(b.number));
    }
    // Specials (season 0) last.
    final order = seasons.keys.toList()..sort((a, b) => a == 0 ? 1 : (b == 0 ? -1 : a.compareTo(b)));
    return _from(_m(j['info']), seasons: {for (final s in order) s: seasons[s]!});
  }
}

/// Something the on-demand player can open. Holds ids, not a URL.
class VodPlayable {
  const VodPlayable({required this.kind, required this.id, required this.ext, required this.title, this.subtitle = ''});

  factory VodPlayable.movie(VodItem m, String ext) =>
      VodPlayable(kind: VodKind.movie, id: m.id, ext: ext, title: m.name, subtitle: m.year > 0 && !m.name.contains('${m.year}') ? '${m.year}' : '');

  factory VodPlayable.episode(VodItem show, VodEpisode e) =>
      VodPlayable(kind: VodKind.series, id: e.id, ext: e.ext, title: show.name, subtitle: '${e.code} · ${e.title}');

  final VodKind kind;
  final String id, ext, title, subtitle;
}

/// 1:02:03, or 4:05 for less than an hour.
String clock(Duration d) {
  if (d.isNegative) d = Duration.zero;
  String two(int n) => n.toString().padLeft(2, '0');
  final m = d.inMinutes % 60, s = two(d.inSeconds % 60);
  return d.inHours > 0 ? '${d.inHours}:${two(m)}:$s' : '$m:$s';
}
