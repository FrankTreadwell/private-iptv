import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'app_controller.dart';
import 'epg.dart' show redactUrl;
import 'vod_genres.dart';
import 'gateway.dart' show ProviderHttpException;

/// Genres, release dates and ratings from The Movie Database (themoviedb.org),
/// by the number the provider lists with each title. Shows are numbered
/// separately there, so here they have negative numbers. The PC looks them up
/// slowly and through the VPN, and keeps them in a file. Phones and TVs never
/// ask TMDB: they keep a copy, and the PC sends them what changed since the
/// version they have (see native/syncsvc/genres.go).
class TmdbGenres extends ChangeNotifier {
  TmdbGenres._();
  static final TmdbGenres instance = TmdbGenres._();

  final _app = AppController.instance;
  final _queue = Queue<int>();
  final _queued = <int>{};
  Map<int, TmdbMovie> known = {};

  /// Names this collection. A copy made from another one (the PC lost its
  /// file, or the device was paired with another PC) can't be updated.
  String base = '';

  /// Goes up with every save that has news; a time, so that it does even if
  /// the PC is put back to an older file. On a phone/TV: what the PC had.
  int version = 0;

  /// The version that titles being looked up now will come with.
  int _nextVersion = 0;
  void _reserveVersion() => _nextVersion = max(version + 1, DateTime.now().millisecondsSinceEpoch);

  /// Goes up when [known] has news worth showing: not for every movie,
  /// because the lists people are looking at would keep moving.
  int revision = 0;
  String? error;
  bool _running = false;
  Future<void>? _loading;
  int _unsaved = 0;
  String _refusedKey = '';

  int get waiting => _queue.length;
  bool get running => _running;

  /// PC: offers the collection to phones and TVs.
  void publishTo(void Function(String json) send) {
    _send = send;
    if (known.isNotEmpty && base.isNotEmpty) send(encode(known, base: base, version: version));
  }

  void Function(String json)? _send;

  static const _workers = 5;
  static const _batch = 4000;

  /// TMDB allows keeping its data for six months.
  static const _refreshDays = 150, _maxDays = 180;

  /// Ratings of new titles still move a lot.
  static const _newDays = 183, _newRefreshDays = 14;
  static int get _today => DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;

  // Replaced in tests.
  @visibleForTesting
  File? file = Platform.environment.containsKey('FLUTTER_TEST')
      ? null
      : Platform.isWindows
          ? File('${Platform.environment['APPDATA']}\\PrivateIPTV\\movie_genres.json')
          : File('${Directory.systemTemp.parent.path}/movie_genres.json'); // app's private data dir
  @visibleForTesting
  late Future<Uint8List> Function(String url) fetch = realFetch;
  @visibleForTesting
  Duration pace = const Duration(milliseconds: 500); // per worker: 10 a second in all
  @visibleForTesting
  Duration retryDelay = const Duration(seconds: 10);

  /// A v3 API key: 32 hex digits.
  static bool validKey(String k) => RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(k);

  /// Through the tunnel only.
  @visibleForTesting
  Future<Uint8List> realFetch(String url) {
    final gw = _app.gateway;
    if (gw == null) throw StateError('VPN is not connected');
    return AppController.fetchViaVpn(gw.fetch(url));
  }

  static String encode(Map<int, TmdbMovie> m, {String base = '', int version = 0}) => jsonEncode({
        'v': 2,
        'base': base,
        'ver': version,
        'movies': {
          for (final e in m.entries)
            '${e.key}': [e.value.day, e.value.language, e.value.genres, e.value.released, e.value.rating, e.value.votes, e.value.rev]
        },
      });

  static Map<int, TmdbMovie> decode(String json) => _parseFile(json).movies;

  static ({String base, int version, bool delta, Map<int, TmdbMovie> movies}) _parseFile(String json) {
    final j = jsonDecode(json) as Map;
    return (base: j['base'] as String? ?? '', version: j['ver'] as int? ?? 0, delta: j['delta'] == true, movies: _movies(j['movies'] as Map));
  }

  static Map<int, TmdbMovie> _movies(Map raw) {
    final oldest = _today - _maxDays;
    return {
      for (final e in raw.entries)
        if ((e.value as List)[0] as int >= oldest)
          int.parse(e.key as String): TmdbMovie((e.value[2] as List).cast<int>().toList(growable: false), e.value[1] as String, e.value[0] as int,
              released: (e.value as List).length > 5 ? e.value[3] as int? : null,
              rating: (e.value as List).length > 5 ? (e.value[4] as num).toDouble() : 0,
              votes: (e.value as List).length > 5 ? e.value[5] as int : 0,
              rev: (e.value as List).length > 6 ? e.value[6] as int : 0),
    };
  }

  /// Reads the saved genres (once).
  Future<void> load() => _loading ??= _load().whenComplete(() => loaded = true);
  bool loaded = false;

  Future<void> _load() async {
    final f = file;
    if (f == null) return;
    try {
      if (!await f.exists()) return;
      final text = await f.readAsString();
      final saved = await Isolate.run(() => _parseFile(text));
      known = {...saved.movies, ...known};
      base = saved.base;
      version = saved.version;
    } catch (_) {
      return; // damaged: looked up again (PC) or sent again (phone/TV)
    }
    if (known.isEmpty) return;
    if (base.isEmpty && !_app.managedByPc) {
      await _save(); // from before versions
      return;
    }
    _show();
    if (_send case final send?) publishTo(send);
  }

  /// Phone/TV: what the PC sent, either everything or ("delta") the titles
  /// that changed since [version] of the same collection.
  Future<void> receive(String json) async {
    await load();
    final had = known;
    final (:got, :movies, :text) = await Isolate.run(() => _merge(had, json));
    if (got.delta && got.base != base) throw StateError('changes to another collection');
    known = movies;
    base = got.base;
    version = got.version;
    if (!got.delta || got.movies.isNotEmpty) _show();
    await _write(text);
  }

  static ({({String base, int version, bool delta, Map<int, TmdbMovie> movies}) got, Map<int, TmdbMovie> movies, String text}) _merge(
      Map<int, TmdbMovie> had, String json) {
    final got = _parseFile(json);
    final oldest = _today - _maxDays;
    final movies = {
      if (got.delta)
        for (final e in had.entries)
          if (e.value.day >= oldest) e.key: e.value,
      ...got.movies,
    };
    return (got: got, movies: movies, text: encode(movies, base: got.base, version: got.version));
  }

  void _show() {
    revision++;
    notifyListeners();
  }

  Future<void> _write(String json) async {
    final f = file;
    if (f == null) return;
    try {
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(json, flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      error = 'The answers from TMDB could not be saved: $e';
      notifyListeners();
    }
  }

  /// PC: looks up those of [ids] not known yet, in this order.
  void want(Iterable<int> ids) {
    if (_app.managedByPc) return;
    final day = _today, recent = _asDate(DateTime.now().subtract(const Duration(days: _newDays)));
    for (final id in ids) {
      if (id != 0 && _due(known[id], day, recent) && _queued.add(id)) _queue.add(id);
    }
    resume();
  }

  /// [recent]: titles released since then (or not yet) are refreshed more often.
  static bool _due(TmdbMovie? k, int day, int recent) {
    if (k == null || k.released == null) return true;
    return day - k.day >= (k.released! >= recent ? _newRefreshDays : _refreshDays);
  }

  /// Whether lookups can run at all: there is a key TMDB hasn't refused.
  bool get enabled => !_app.managedByPc && validKey(_app.settings.tmdbKey) && _app.settings.tmdbKey != _refusedKey;

  bool get _ready {
    return enabled && _app.vpnUp && !_app.resetting;
  }

  /// Starts or continues if there is something to do. Safe to call often.
  void resume() {
    if (_running || _queue.isEmpty || !_ready) return;
    _running = true;
    _reserveVersion();
    error = null;
    notifyListeners();
    unawaited(_run());
  }

  Future<void> _run() async {
    var fails = 0;
    DateTime? hold; // after "too many requests" or a failure, for all workers

    Future<void> worker() async {
      while (_queue.isNotEmpty && _ready && fails < 20) {
        final wait = hold?.difference(DateTime.now()) ?? Duration.zero;
        if (wait > Duration.zero) {
          await Future<void>.delayed(wait);
          continue;
        }
        final id = _queue.removeFirst();
        final next = Future<void>.delayed(pace);
        final key = _app.settings.tmdbKey;
        TmdbMovie? got;
        try {
          final body = await fetch('https://api.themoviedb.org/3/${id > 0 ? 'movie' : 'tv'}/${id.abs()}?api_key=$key');
          got = _parse(body, _nextVersion);
          fails = 0;
        } on ProviderHttpException catch (e) {
          if (e.status == 404) {
            got = TmdbMovie(const [], '', _today, released: 0, rev: _nextVersion); // not in TMDB (any more)
            fails = 0;
          } else {
            if (e.status == 401) {
              _refusedKey = key;
              error = 'TMDB refused the key. Check it, or paste a new one.';
            } else {
              if (e.status != 429) error = 'TMDB answered with error ${e.status}.';
              fails++;
              hold = DateTime.now().add(retryDelay);
            }
          }
        } catch (e) {
          fails++;
          error = 'TMDB could not be reached: ${redactUrl('$e')}';
          hold = DateTime.now().add(retryDelay);
        }
        if (got == null) {
          _queue.addFirst(id);
        } else {
          _queued.remove(id);
          known[id] = got;
          if (key != _refusedKey) error = null;
          if (++_unsaved % 100 == 0) notifyListeners(); // the count in Settings
          if (_unsaved >= _batch) await _save();
        }
        await next;
      }
    }

    await Future.wait([for (var i = 0; i < _workers; i++) worker()]);
    if (_unsaved > 0) await _save();
    _running = false;
    notifyListeners();
    // Gave up for now (site down?): try again later, by itself.
    if (fails >= 20) Timer(const Duration(minutes: 10), resume);
  }

  Future<void> _save() async {
    _unsaved = 0;
    if (base.isEmpty) base = List.generate(16, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
    if (_nextVersion <= version) _reserveVersion();
    version = _nextVersion;
    _reserveVersion(); // what comes in from now on is for the next save
    final text = encode(known, base: base, version: version);
    _show();
    // Saved first: devices must not have a version this PC could forget.
    await _write(text);
    _send?.call(text);
  }

  static int _asDate(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

  /// "2019-05-31" -> 20190531
  static int _date(Object? s) =>
      s is String && RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(s) ? int.parse(s.replaceAll('-', '')) : 0;

  static TmdbMovie _parse(Uint8List body, int rev) {
    final j = jsonDecode(utf8.decode(body, allowMalformed: true)) as Map<String, dynamic>;
    return TmdbMovie(
      [for (final g in j['genres'] as List? ?? const []) ((g as Map)['id'] as num).toInt()],
      j['original_language'] as String? ?? '',
      _today,
      released: _date(j['release_date'] ?? j['first_air_date']),
      rating: (j['vote_average'] as num? ?? 0).toDouble(),
      votes: (j['vote_count'] as num? ?? 0).toInt(),
      rev: rev,
    );
  }

  @visibleForTesting
  void clear() {
    known = {};
    base = '';
    version = _nextVersion = 0;
    _queue.clear();
    _queued.clear();
    _loading = null;
    loaded = false;
    _refusedKey = '';
    _unsaved = 0;
    error = null;
  }
}
