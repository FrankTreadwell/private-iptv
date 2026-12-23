import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'app_controller.dart';
import 'epg.dart' show redactUrl;
import 'vod_genres.dart';
import 'gateway.dart' show ProviderHttpException;

/// Movie genres from The Movie Database (themoviedb.org), by the number the
/// provider lists with each movie. The PC looks them up once, slowly and
/// through the VPN, and keeps them in a file; phones and TVs get the finished
/// file from the PC (see PcSyncServer) and never ask TMDB.
class TmdbGenres extends ChangeNotifier {
  TmdbGenres._();
  static final TmdbGenres instance = TmdbGenres._();

  final _app = AppController.instance;
  final _queue = Queue<int>();
  final _queued = <int>{};
  Map<int, TmdbMovie> known = {};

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

  /// PC: sends the finished genres to phones and TVs.
  void publishTo(void Function(String json) send) {
    _send = send;
    if (known.isNotEmpty) send(encode(known));
  }

  void Function(String json)? _send;

  static const _workers = 5;
  static const _batch = 4000;

  /// TMDB allows keeping its data for six months.
  static const _refreshDays = 150, _maxDays = 180;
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

  static String encode(Map<int, TmdbMovie> m) => jsonEncode({
        'v': 1,
        'movies': {for (final e in m.entries) '${e.key}': [e.value.day, e.value.language, e.value.genres]},
      });

  static Map<int, TmdbMovie> decode(String json) {
    final oldest = _today - _maxDays;
    return {
      for (final e in ((jsonDecode(json) as Map)['movies'] as Map).entries)
        if ((e.value as List)[0] as int >= oldest)
          int.parse(e.key as String): TmdbMovie((e.value[2] as List).cast<int>().toList(growable: false), e.value[1] as String, e.value[0] as int),
    };
  }

  /// Reads the saved genres (once).
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final f = file;
    if (f == null) return;
    try {
      if (!await f.exists()) return;
      final text = await f.readAsString();
      final saved = await Isolate.run(() => decode(text));
      known = {...saved, ...known};
    } catch (_) {
      return; // damaged: they are looked up again
    }
    if (known.isEmpty) return;
    _publish();
  }

  /// Phone/TV: the genres the PC sent.
  Future<void> receive(String json) async {
    known = await Isolate.run(() => decode(json));
    _loading ??= Future.value();
    revision++;
    notifyListeners();
    await _write(json);
  }

  void _publish() {
    revision++;
    notifyListeners();
    _send?.call(encode(known));
  }

  Future<void> _write(String json) async {
    final f = file;
    if (f == null) return;
    try {
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(json, flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      error = 'Movie genres could not be saved: $e';
      notifyListeners();
    }
  }

  /// PC: looks up those of [ids] not known yet, in this order.
  void want(Iterable<int> ids) {
    if (_app.managedByPc) return;
    final old = _today - _refreshDays;
    for (final id in ids) {
      final k = known[id];
      if (id > 0 && (k == null || k.day < old) && _queued.add(id)) _queue.add(id);
    }
    resume();
  }

  bool get _ready {
    final key = _app.settings.tmdbKey;
    return validKey(key) && key != _refusedKey && _app.vpnUp && !_app.resetting && !_app.managedByPc;
  }

  /// Starts or continues if there is something to do. Safe to call often.
  void resume() {
    if (_running || _queue.isEmpty || !_ready) return;
    _running = true;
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
          got = _parse(await fetch('https://api.themoviedb.org/3/movie/$id?api_key=$key'));
          fails = 0;
        } on ProviderHttpException catch (e) {
          if (e.status == 404) {
            got = TmdbMovie(const [], '', _today); // not in TMDB (any more)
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
    _publish();
    await _write(encode(known));
  }

  static TmdbMovie _parse(Uint8List body) {
    final j = jsonDecode(utf8.decode(body, allowMalformed: true)) as Map<String, dynamic>;
    return TmdbMovie(
      [for (final g in j['genres'] as List? ?? const []) ((g as Map)['id'] as num).toInt()],
      j['original_language'] as String? ?? '',
      _today,
    );
  }

  @visibleForTesting
  void clear() {
    known = {};
    _queue.clear();
    _queued.clear();
    _loading = null;
    _refusedKey = '';
    _unsaved = 0;
    error = null;
  }
}
