import 'dart:convert';

import 'vod_genres.dart';
import 'vod_versions.dart';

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
    int year = 0,
    this.rating = 0,
    this.added = 0,
    this.ext = '',
    this.tmdb = 0,
    this.genreText = '',
    this.genres = 0,
    this.released = 0,
    this.votes = 0,
    this.quality,
    this.versions = const [],
    String? title,
    String? searchKey,
  })  : year = year > 0 ? year : VodVersions.year(name),
        title = title ??= VodVersions.title(name),
        searchKey = searchKey ?? foldTitle(title);

  /// One entry for several copies of a title, the best first.
  factory VodItem.joined(List<VodItem> all, {required String title}) {
    final best = all.first;
    T first<T>(T Function(VodItem) of, T none) => all.map(of).firstWhere((v) => v != none, orElse: () => none);
    var genres = all.fold(0, (m, it) => m | it.genres);
    if (genres != VodGenre.other.bit) genres &= ~VodGenre.other.bit;
    if (genres & VodGenre.anime.bit != 0) genres &= ~VodGenre.animation.bit;
    return VodItem(
      kind: best.kind, id: best.id, name: best.name, title: title, quality: best.quality, ext: best.ext, //
      categories: {for (final it in all) ...it.categories}.toList(growable: false),
      poster: first((it) => it.poster, ''),
      year: first((it) => it.year, 0),
      rating: first((it) => it.rating, 0),
      added: all.map((it) => it.added).reduce((a, b) => a > b ? a : b),
      tmdb: first((it) => it.tmdb, 0),
      genreText: first((it) => it.genreText, ''),
      genres: genres,
      released: first((it) => it.released, 0),
      versions: all,
      searchKey: {for (final it in all) it.searchKey}.join(' '),
    );
  }

  final VodKind kind;
  final String id, name, poster, ext;

  /// [name] without the provider's labels and the year, to show.
  final String title;

  /// Set by [VodVersions.merge]. [versions] is empty for a single copy.
  final VodQuality? quality;
  final List<VodItem> versions;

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

  /// 20190531, 0 = only [year] is known, if that.
  final int released;

  /// How many people [rating] comes from, 0 = unknown.
  final int votes;

  /// To sort by. With only a year, a title added in that year counts as
  /// released when it was added: new films get there soon after release.
  int get releasedAbout {
    if (released > 0 || year == 0) return released;
    final d = DateTime.fromMillisecondsSinceEpoch(added * 1000, isUtc: true);
    return d.year == year ? year * 10000 + d.month * 100 + d.day : year * 10000;
  }

  /// To sort by: a rating by few people counts as closer to average, or
  /// unknown films with a single 10 would be on top.
  double get score => rating == 0 ? 0 : (rating * (votes + 1) + 6.5 * 500) / (votes + 1 + 500);

  /// To sort by: "The Matrix" is under M.
  late final String sortTitle = foldTitle(title).replaceFirst(RegExp(r'^(the|an?) (?=.)'), '');

  /// [title] prepared for searching (see [foldTitle]).
  final String searchKey;

  /// What it goes by in WatchHistory, the best first: its TMDB number, or its
  /// title and year. Italian copies, which are an entry of their own, too.
  late final List<String> watchKeys = () {
    final start = '${kind == VodKind.movie ? 'm' : 's'}|${quality?.language ?? ''}|';
    return [if (tmdb > 0) '${start}t$tmdb', '$start${versions.isEmpty ? searchKey : foldTitle(title)}|$year'];
  }();

  VodItem inCategories(List<int> categories) => _copy(categories, genres);
  VodItem withGenres(int genres) => _copy(categories, genres);

  VodItem withQuality(VodQuality q) => _copy(categories, genres, q);

  /// With what TMDB says, unless its film is clearly another one (the
  /// provider's number is wrong).
  VodItem withTmdb(TmdbMovie t, int genres) {
    final at = t.released ?? 0;
    if (t.released == null || year > 0 && at > 0 && (at ~/ 10000 - year).abs() > 2) return withGenres(genres);
    return _copy(categories, genres, null, at > 0 ? at : null, t.votes > 0 ? t : null);
  }

  VodItem _copy(List<int> categories, int genres, [VodQuality? q, int? date, TmdbMovie? rated]) => VodItem(
      kind: kind, id: id, name: name, categories: categories, poster: poster, added: added, ext: ext, //
      year: year > 0 || date == null ? year : date ~/ 10000, released: date ?? released, //
      rating: rated?.rating ?? rating, votes: rated?.votes ?? votes, //
      tmdb: tmdb, genreText: genreText, genres: genres, title: title, searchKey: searchKey, quality: q ?? quality, versions: versions);
}

enum VodSort {
  released('Release date'),
  rating('Highest rated'),
  title('A–Z');

  const VodSort(this.label);
  final String label;

  /// A sorted copy. Titles without a date or a rating come last.
  List<VodItem> apply(List<VodItem> items) {
    int by(VodItem a, VodItem b) {
      final c = switch (this) {
        released => b.releasedAbout.compareTo(a.releasedAbout),
        rating => b.score.compareTo(a.score),
        title => _letterFirst(a.sortTitle).compareTo(_letterFirst(b.sortTitle)),
      };
      if (c != 0) return c;
      final t = a.sortTitle.compareTo(b.sortTitle);
      if (t != 0) return t;
      final d = b.releasedAbout.compareTo(a.releasedAbout);
      return d != 0 ? d : a.id.compareTo(b.id);
    }

    return items.toList()..sort(by);
  }

  // A to Z, then numbers and other alphabets.
  static bool _isLetter(String s) => s.isNotEmpty && s.codeUnitAt(0) >= 0x61 && s.codeUnitAt(0) <= 0x7a;
  static String _letterFirst(String s) => _isLetter(s) ? s : '~$s';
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

  /// Every title by its [VodItem.watchKeys].
  late final Map<String, VodItem> byWatchKey = () {
    final out = <String, VodItem>{};
    for (final it in items) {
      for (final k in it.watchKeys) {
        out.putIfAbsent(k, () => it);
      }
    }
    return out;
  }();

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
            released: e.length > 10 ? e[10] as int : 0,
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

  /// The next of [all] (seasons in order, specials last) in or after this
  /// season. Nothing leads to the specials or from them to a season.
  static VodEpisode? after(List<VodEpisode> all, int season, int number) =>
      all.where((e) => e.season == season ? e.number > number : season != 0 && e.season > season).firstOrNull;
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

  /// The first copy's episodes, with those it lacks from the next ones: a 4K
  /// copy often has the latest season only.
  static Map<int, List<VodEpisode>> joinSeasons(Iterable<VodDetails> copies) {
    final all = <int, Map<int, VodEpisode>>{};
    final doubles = <int, List<VodEpisode>>{}; // numbered twice within a copy
    for (final d in copies) {
      for (final MapEntry(key: s, value: eps) in d.seasons.entries) {
        final had = {...?all[s]?.keys};
        for (final e in eps) {
          if (had.contains(e.number)) continue;
          final season = all[s] ??= {};
          season.containsKey(e.number) ? (doubles[s] ??= []).add(e) : season[e.number] = e;
        }
      }
    }
    return {
      for (final s in all.keys.toList()..sort(_specialsLast))
        s: [...all[s]!.values, ...?doubles[s]]..sort((a, b) => a.number.compareTo(b.number)),
    };
  }

  static int _specialsLast(int a, int b) => a == b ? 0 : (a == 0 ? 1 : (b == 0 ? -1 : a.compareTo(b)));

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

  /// "P+ - Frasier (2023) - S01E01 - The Good Father": all but the last part
  /// is on the screen already.
  static final _showAndCode = RegExp(r'^.*\bS\d{1,3} ?E\d{1,4}\b[\s:.–-]*', caseSensitive: false);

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
        final title = _s(e['title']).replaceFirst(_showAndCode, '');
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
    final order = seasons.keys.toList()..sort(_specialsLast);
    return _from(_m(j['info']), seasons: {for (final s in order) s: seasons[s]!});
  }
}

/// Something the on-demand player can open. Holds ids, not a URL.
class VodPlayable {
  const VodPlayable(
      {required this.kind,
      required this.id,
      required this.ext,
      required this.title,
      this.subtitle = '',
      this.original = '',
      this.item,
      this.episode,
      this.start,
      this.episodes});

  /// [copy] is one of [m]'s versions.
  factory VodPlayable.movie(VodItem m, String ext, {VodItem? copy, String original = '', Duration? start}) => VodPlayable(
      kind: VodKind.movie, id: (copy ?? m).id, ext: ext, title: m.title, subtitle: m.year > 0 ? '${m.year}' : '', original: original, //
      item: m, start: start);

  /// [episodes]: all there are, in order. Asked again each time, because they
  /// may still be loading.
  factory VodPlayable.episode(VodItem show, VodEpisode e, {String original = '', Duration? start, List<VodEpisode> Function()? episodes}) => VodPlayable(
      kind: VodKind.series, id: e.id, ext: e.ext, title: show.title, subtitle: '${e.code} · ${e.title}', original: original, //
      item: show, episode: e, start: start, episodes: episodes);

  final VodKind kind;
  final String id, ext, title, subtitle;

  /// Its original language ("ja"), empty if unknown.
  final String original;

  /// The movie or show, and which episode of it: to note how far it was watched.
  final VodItem? item;
  final VodEpisode? episode;

  /// Where to start, null = the beginning.
  final Duration? start;
  final List<VodEpisode> Function()? episodes;

  VodEpisode? get nextEpisode {
    final e = episode;
    return e == null ? null : VodEpisode.after(episodes?.call() ?? const [], e.season, e.number);
  }

  VodPlayable? next({Duration? start}) => switch (nextEpisode) {
        final e? => VodPlayable.episode(item!, e, original: original, start: start, episodes: episodes),
        _ => null,
      };

  /// The same for all episodes of a show.
  String get choiceKey => '${kind.name} $title';
}

/// 1:02:03, or 4:05 for less than an hour.
String clock(Duration d) {
  if (d.isNegative) d = Duration.zero;
  String two(int n) => n.toString().padLeft(2, '0');
  final m = d.inMinutes % 60, s = two(d.inSeconds % 60);
  return d.inHours > 0 ? '${d.inHours}:${two(m)}:$s' : '$m:$s';
}
