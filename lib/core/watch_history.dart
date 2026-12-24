import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'app_controller.dart';
import 'vod.dart';

/// How far somebody got with a movie or an episode.
class WatchMark {
  const WatchMark(this.at, this.position, this.duration, {this.done = false, this.next});
  final int at; // when, in ms

  /// Where to resume; zero = nothing to resume.
  final Duration position, duration;

  /// Watched to the end once (also while it is being watched again).
  final bool done;

  /// The season and number of the episode after this one, null if there was none.
  final (int, int)? next;

  bool get started => position > Duration.zero;
  double get fraction => duration > Duration.zero ? (position.inSeconds / duration.inSeconds).clamp(0, 1).toDouble() : 0;
  Duration get left => duration - position;
}

/// Something to go on with: a movie, or the episode of a show that is next.
class ContinueEntry {
  const ContinueEntry(this.item, this.mark, {this.season, this.number});
  final VodItem item;

  /// Null for an episode not started yet.
  final WatchMark? mark;
  final int? season, number;

  String get caption => [
        if (season != null) 'S$season E$number',
        if (mark case final m? when m.started) '${(m.left.inSeconds / 60).ceil()} min left' else 'Next episode',
      ].join(' · ');
}

/// What each profile has watched and its favorite movies and shows.
///
/// It is a set of small records with the time they were made; for each the
/// newest wins, whatever order they arrive in. So the PC can put together what
/// all devices send, and every device ends up with the same. Titles go by
/// their TMDB number (or name and year), episodes by season and number: never
/// by the provider's ids, which differ per copy and change with the provider.
///
/// Records, per profile (times in ms, positions in seconds):
///   f|title        [at, 1 or 0]                       favorite
///   w|title        [at, position, duration, watched]  movie
///   w|title|1.3    [... the same, next season, next number]
///   h|title        [at]                               not in Continue watching
class WatchHistory extends ChangeNotifier {
  WatchHistory._();
  static final WatchHistory instance = WatchHistory._();

  Map<String, Map<String, List<int>>> _all = {};

  /// Phone/TV: what the PC doesn't have yet.
  final _pending = <(String, String)>{};
  bool _device = false;
  void Function()? _send;

  /// The PC offers every change to its devices, a device sends it to the PC.
  void attach(void Function() send, {required bool device}) {
    _send = send;
    _device = device;
  }

  /// Goes up with every change, also those that came from other devices.
  int revision = 0;

  static String get _profile => AppController.instance.settings.activeProfile.id;

  // ---- Reading ----

  Map<String, _Title> _titles = {};
  (String, int)? _titlesOf;

  /// The records of the active profile, by title.
  Map<String, _Title> get _index {
    final of = (_profile, revision);
    if (of == _titlesOf) return _titles;
    _titlesOf = of;
    final out = <String, _Title>{};
    for (final MapEntry(key: k, value: v) in (_all[of.$1] ?? const <String, List<int>>{}).entries) {
      var title = k.substring(2);
      (int, int)? episode;
      if (k.startsWith('w|s|')) {
        final cut = title.lastIndexOf('|');
        final e = title.substring(cut + 1).split('.').map(int.tryParse).toList();
        if (e.length != 2 || e[0] == null || e[1] == null) continue;
        episode = (e[0]!, e[1]!);
        title = title.substring(0, cut);
      }
      final t = out[title] ??= _Title();
      switch (k[0]) {
        case 'f':
          t.favorite = v.length > 1 && v[1] == 1 ? v[0] : 0;
        case 'h':
          t.hidden = v[0];
        case 'w' when v.length > 3:
          final m = WatchMark(v[0], Duration(seconds: v[1]), Duration(seconds: v[2]),
              done: v[3] == 1, next: v.length > 5 ? (v[4], v[5]) : null);
          episode == null ? t.movie = m : t.episodes[episode] = m;
      }
    }
    return _titles = out;
  }

  /// The name [it] has here: one already in use, or its first.
  String _keyOf(VodItem it) => it.watchKeys.firstWhere(_index.containsKey, orElse: () => it.watchKeys.first);
  _Title? _of(VodItem it) => _index.isEmpty ? null : _index[_keyOf(it)];

  bool isFavorite(VodItem it) => (_of(it)?.favorite ?? 0) > 0;
  WatchMark? movie(VodItem it) => _of(it)?.movie;
  WatchMark? episode(VodItem show, int season, int number) => _of(show)?.episodes[(season, number)];

  /// Newest first.
  List<VodItem> favorites(VodCatalog cat) => [
        for (final (it, t) in _known(cat, (t) => t.favorite)) if (t.favorite > 0) it,
      ];

  /// Movies and episodes to resume, and shows with another episode, the last
  /// watched first.
  List<ContinueEntry> continueWatching(VodCatalog cat) => [
        for (final (it, t) in _known(cat, (t) => t.last?.$2.at ?? 0))
          if (_continue(it, t) case final c?) c,
      ];

  bool inContinue(VodItem it) {
    final t = _of(it);
    return t != null && _continue(it, t) != null;
  }

  List<(VodItem, _Title)> _known(VodCatalog cat, int Function(_Title) at) {
    if (_index.isEmpty) return const [];
    final seen = <VodItem>{};
    return [
      for (final e in _index.entries)
        if (at(e.value) > 0)
          if (cat.byWatchKey[e.key] case final it? when _keyOf(it) == e.key && seen.add(it)) (it, e.value),
    ]..sort((a, b) => at(b.$2).compareTo(at(a.$2)));
  }

  static ContinueEntry? _continue(VodItem it, _Title t) {
    if (it.kind == VodKind.movie) {
      final m = t.movie;
      return m != null && m.started && m.at > t.hidden ? ContinueEntry(it, m) : null;
    }
    final last = t.last;
    if (last == null || last.$2.at <= t.hidden) return null;
    final ((s, n), m) = last;
    if (m.started) return ContinueEntry(it, m, season: s, number: n);
    final next = m.next;
    if (next == null) return null;
    return ContinueEntry(it, t.episodes[next], season: next.$1, number: next.$2);
  }

  /// Which of a show's [episodes] (all, in order) to play next: the one last
  /// watched if it isn't finished, else the one after it. The first if none
  /// was watched, or nothing is left.
  VodEpisode? upNext(VodItem show, List<VodEpisode> episodes) {
    final last = _of(show)?.last;
    if (last != null) {
      final ((s, n), m) = last;
      final now = m.started ? episodes.where((e) => e.season == s && e.number == n).firstOrNull : null;
      if (now ?? VodEpisode.after(episodes, s, n) case final e?) return e;
    }
    return episodes.firstOrNull;
  }

  // ---- Changing ----

  void toggleFavorite(VodItem it) => _put(_profile, 'f|${_keyOf(it)}', [isFavorite(it) ? 0 : 1]);

  /// Until it is watched again.
  void removeFromContinue(VodItem it) => _put(_profile, 'h|${_keyOf(it)}', [], after: _of(it)?.last?.$2.at ?? 0);

  void setWatched(VodItem it, bool watched, {VodEpisode? episode, VodEpisode? next}) {
    final m = episode == null ? movie(it) : this.episode(it, episode.season, episode.number);
    recorder(it, episode: episode)._write(0, m?.duration.inSeconds ?? 0, watched, next, send: true);
  }

  /// To note how far playing [it] gets, for the profile that is active now.
  WatchRecorder recorder(VodItem it, {VodEpisode? episode}) =>
      WatchRecorder._(this, _profile, 'w|${_keyOf(it)}${episode == null ? '' : '|${episode.season}.${episode.number}'}');

  static const _sendEvery = Duration(minutes: 2);
  DateTime _sent = DateTime.fromMillisecondsSinceEpoch(0);

  void _put(String profile, String key, List<int> value, {bool send = true, int after = 0}) {
    final mine = _all[profile] ??= {};
    final now = DateTime.now().millisecondsSinceEpoch;
    // Newer than what is there, even if that came from a device whose clock is ahead.
    final had = max(mine[key]?.first ?? 0, after);
    mine[key] = [now > had ? now : had + 1, ...value];
    if (_device) _pending.add((profile, key));
    _changed();
    if (send || DateTime.now().difference(_sent) >= _sendEvery) _sendNow();
  }

  void _sendNow() {
    _sent = DateTime.now();
    _send?.call();
  }

  void _changed() {
    revision++;
    notifyListeners();
    unawaited(_save());
  }

  // ---- PC <-> devices ----

  String encode() => jsonEncode({'v': 1, 'profiles': _all});

  /// Phone/TV: what to send to the PC, null if it has everything.
  Map<String, Object?>? get pending {
    if (_pending.isEmpty) return null;
    final out = <String, Map<String, List<int>>>{};
    for (final (p, k) in _pending) {
      if (_all[p]?[k] case final v?) (out[p] ??= {})[k] = v;
    }
    return out;
  }

  /// PC: takes what devices sent and passes it on.
  Future<void> mergeFromDevice(Object? raw) async {
    if (raw == null) return;
    await load();
    if (_merge(_decode(raw))) {
      _changed();
      _sendNow();
    }
  }

  /// Phone/TV: everything the PC has. What it lacks is sent again, so a PC
  /// that lost its file gets it back.
  Future<void> receive(String json) async {
    await load();
    final j = json.length < 100000 ? jsonDecode(json) : await Isolate.run(() => jsonDecode(json));
    final pc = _decode((j as Map)['profiles']);
    final had = {..._pending};
    final changed = _merge(pc);
    _pending.clear();
    for (final MapEntry(key: p, value: records) in _all.entries) {
      for (final MapEntry(key: k, value: v) in records.entries) {
        final theirs = pc[p]?[k];
        if (theirs == null || _newer(v, theirs)) _pending.add((p, k));
      }
    }
    if (changed) {
      _changed();
    } else if (!setEquals(had, _pending)) {
      unawaited(_save());
    }
    if (_pending.any((k) => !had.contains(k))) _sendNow();
  }

  bool _merge(Map<String, Map<String, List<int>>> from) {
    var changed = false;
    for (final MapEntry(key: p, value: records) in from.entries) {
      final mine = _all[p] ??= {};
      for (final MapEntry(key: k, value: v) in records.entries) {
        final had = mine[k];
        if (had != null && !_newer(v, had)) continue;
        mine[k] = v;
        changed = true;
      }
    }
    return changed;
  }

  /// The same answer everywhere, also if two were made in the same moment.
  static bool _newer(List<int> a, List<int> b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return a.length > b.length;
  }

  static final _validKey = RegExp(r'^[fwh]\|[ms]\|');

  static Map<String, Map<String, List<int>>> _decode(Object? raw) {
    // Favorites taken off and titles hidden long ago needn't be remembered.
    final old = DateTime.now().subtract(const Duration(days: 365)).millisecondsSinceEpoch;
    final out = <String, Map<String, List<int>>>{};
    if (raw is! Map) return out;
    raw.forEach((p, records) {
      if (p is! String || records is! Map) return;
      records.forEach((k, v) {
        if (k is! String || !_validKey.hasMatch(k) || v is! List || v.isEmpty || v.any((n) => n is! int)) return;
        final n = v.cast<int>().toList(growable: false);
        if (n[0] < old && (k[0] == 'h' || k[0] == 'f' && n.last == 0)) return;
        (out[p] ??= {})[k] = n;
      });
    });
    return out;
  }

  // ---- The file ----

  // Replaced in tests.
  @visibleForTesting
  File? file = Platform.environment.containsKey('FLUTTER_TEST')
      ? null
      : Platform.isWindows
          ? File('${Platform.environment['APPDATA']}\\PrivateIPTV\\watched.json')
          : File('${Directory.systemTemp.parent.path}/watched.json'); // app's private data dir

  /// Why the last save failed, null if it worked. Shown by SaveErrorBanner.
  final saveError = ValueNotifier<String?>(null);

  Future<void>? _loading;
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final f = file;
    if (f == null) return;
    for (final from in [f, File('${f.path}.bak')]) {
      try {
        if (!await from.exists()) continue;
        final j = jsonDecode(await from.readAsString()) as Map;
        for (final k in (j['pending'] as List? ?? const []).cast<List<dynamic>>()) {
          _pending.add((k[0] as String, k[1] as String));
        }
        if (_merge(_decode(j['profiles']))) {
          revision++;
          notifyListeners();
        }
        return;
      } catch (_) {
        // Damaged: the copy from the save before it.
      }
    }
  }

  bool _dirty = false;
  Future<void>? _saving;

  /// One save at a time; changes made meanwhile go into the next one.
  Future<void> _save() {
    _dirty = true;
    return _saving ??= _saveAll().whenComplete(() {
      _saving = null;
      if (_dirty && file != null) unawaited(_save());
    });
  }

  Future<void> _saveAll() async {
    final f = file;
    if (f == null) return;
    await load(); // never write before what is there was read
    while (_dirty) {
      _dirty = false;
      try {
        await _write(
            f,
            jsonEncode({
              'v': 1,
              'profiles': _all,
              if (_pending.isNotEmpty) 'pending': [for (final (p, k) in _pending) [p, k]],
            }));
        saveError.value = null;
      } catch (e) {
        saveError.value = 'What you watched and your favorite titles could not be saved: $e';
      }
    }
  }

  static Future<void> _write(File f, String text) async {
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    if (await f.exists()) await f.copy('${f.path}.bak');
    // Windows refuses while anything (a virus scanner) has the file open.
    for (var attempt = 1;; attempt++) {
      try {
        await tmp.rename(f.path);
        return;
      } on FileSystemException {
        if (attempt == 8) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 50 * attempt));
      }
    }
  }

  @visibleForTesting
  Future<void> flush() async => _saving;

  @visibleForTesting
  void clear() {
    _all = {};
    _pending.clear();
    _loading = null;
    _send = null;
    _device = false;
    _sent = DateTime.fromMillisecondsSinceEpoch(0);
    saveError.value = null;
    revision++;
  }
}

class _Title {
  int favorite = 0; // when, 0 = no
  int hidden = 0;
  WatchMark? movie;
  final episodes = <(int, int), WatchMark>{};

  /// The movie, or the episode somebody watched last.
  late final ((int, int), WatchMark)? last = () {
    if (movie case final m?) return ((0, 0), m);
    ((int, int), WatchMark)? best;
    for (final e in episodes.entries) {
      if ((e.value.started || e.value.done) && e.value.at > (best?.$2.at ?? 0)) best = (e.key, e.value);
    }
    return best;
  }();
}

/// Notes how far playback got (see [WatchHistory.recorder]).
class WatchRecorder {
  WatchRecorder._(this._history, this._profile, this._key);
  final WatchHistory _history;
  final String _profile, _key;

  static const _every = Duration(seconds: 30), _least = Duration(seconds: 60);
  DateTime? _noted;
  (int, bool)? _last;

  /// The end without the credits.
  static bool isDone(Duration position, Duration duration, {required bool movie}) =>
      duration > Duration.zero && (duration - position).inSeconds <= duration.inSeconds * (movie ? 0.08 : 0.05);

  /// Call often while playing; [settle] when it pauses, stops or ends. A look
  /// at the first minute doesn't count.
  void update(Duration position, Duration duration, {VodEpisode? next, bool settle = false}) {
    final now = DateTime.now();
    if (!settle && _noted != null && now.difference(_noted!) < _every) return;
    if (duration <= Duration.zero || position < _least && duration > _least * 2) return;
    _noted = now;
    final finished = isDone(position, duration, movie: _key.startsWith('w|m|'));
    final had = _history._all[_profile]?[_key];
    final at = finished ? 0 : position.inSeconds, done = finished || had != null && had.length > 3 && had[3] == 1;
    if (_last == (at, done)) {
      // Already noted; it may still have to go to the other devices.
      if (settle && _unsent) _history._sendNow();
      if (settle) _unsent = false;
      return;
    }
    _last = (at, done);
    _write(at, duration.inSeconds, done, next, send: settle || finished);
    _unsent = !settle && !finished;
  }

  bool _unsent = false;

  /// This is now the newest of its title, also if the others came from a
  /// device whose clock is ahead.
  int get _latest {
    final title = _key.startsWith('w|s|') ? _key.substring(2, _key.lastIndexOf('|')) : _key.substring(2);
    var at = 0;
    for (final e in (_history._all[_profile] ?? const <String, List<int>>{}).entries) {
      if (e.key == 'h|$title' || e.key.startsWith('w|$title|')) at = max(at, e.value.first);
    }
    return at;
  }

  void _write(int at, int duration, bool done, VodEpisode? next, {required bool send}) =>
      _history._put(_profile, _key, [at, duration, done ? 1 : 0, if (next != null) ...[next.season, next.number]], send: send, after: _latest);
}
