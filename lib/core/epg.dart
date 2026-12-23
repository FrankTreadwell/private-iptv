import 'dart:convert';

import 'm3u.dart';

class Programme {
  const Programme(this.start, this.stop, this.title, this.desc, {this.categories = '', this.live = false});

  /// Unix seconds.
  final int start, stop;
  final String title, desc;

  /// "|"-joined XMLTV categories; the Go core only keeps them for sports.
  final String categories;

  /// XMLTV `<live/>`.
  final bool live;

  DateTime get startTime => DateTime.fromMillisecondsSinceEpoch(start * 1000);
  DateTime get stopTime => DateTime.fromMillisecondsSinceEpoch(stop * 1000);

  double progress(int nowSec) => stop <= start ? 0 : ((nowSec - start) / (stop - start)).clamp(0.0, 1.0);
}

class EpgSource {
  const EpgSource(this.url, this.ok, this.error, this.channels, this.programmes);
  final String url;
  final bool ok;
  final String? error;
  final int channels, programmes;
}

/// " vs ", " v ", " at ", " @ ": a listing that names two sides.
final _vsRe = RegExp(r'\s(vs\.?|v|at|@)\s', caseSensitive: false);

/// A listing that looks like a sports event (for the Sports hub).
bool isSportyProgramme(Programme p) => p.categories.isNotEmpty || _vsRe.hasMatch(p.title) || _vsRe.hasMatch(p.desc);

class Epg {
  /// Built where the guide is decoded (a background isolate), so the sports
  /// listings are picked out there and not on the UI thread.
  Epg(this._channels, this._map, this.programmes, this.sources)
      : loadedAt = DateTime.now(),
        sporty = [
          for (final ps in _channels)
            if (ps.any(isSportyProgramme)) [for (final p in ps) if (isSportyProgramme(p)) p] else const <Programme>[],
        ];

  final List<List<Programme>> _channels;
  final Map<String, int> _map;
  final int programmes;
  final List<EpgSource> sources;
  final DateTime loadedAt;

  /// Per guide channel (same order as the guide), its sports-like listings.
  final List<List<Programme>> sporty;

  /// EPG key -> guide channel index (see [sporty]).
  Map<String, int> get keyMap => _map;

  int get matchedChannels => _map.length;

  List<Programme> forChannel(Channel c) {
    final i = _map[c.epgKey];
    return i == null ? const [] : _channels[i];
  }

  /// Index of the first programme whose stop is after [t] (binary search).
  static int _firstEndingAfter(List<Programme> ps, int t) {
    var lo = 0, hi = ps.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (ps[mid].stop <= t) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// (now, next) for a channel at [nowSec].
  (Programme?, Programme?) nowNext(Channel c, int nowSec) {
    final ps = forChannel(c);
    if (ps.isEmpty) return (null, null);
    final i = _firstEndingAfter(ps, nowSec);
    if (i >= ps.length) return (null, null);
    final cur = ps[i].start <= nowSec ? ps[i] : null;
    final nextIdx = cur == null ? i : i + 1;
    return (cur, nextIdx < ps.length ? ps[nextIdx] : null);
  }

  /// Programmes overlapping [from, to).
  Iterable<Programme> range(Channel c, int from, int to) sync* {
    final ps = forChannel(c);
    for (var i = _firstEndingAfter(ps, from); i < ps.length && ps[i].start < to; i++) {
      yield ps[i];
    }
  }

  /// Parses the Go core's JSON (run inside an isolate).
  static Epg fromJson(String raw) {
    final j = jsonDecode(raw) as Map<String, dynamic>;
    if (j['error'] != null) throw Exception(j['error']);
    final chans = <List<Programme>>[
      for (final rows in (j['channels'] as List))
        [
          for (final r in (rows as List))
            Programme(
              (r[0] as num).toInt(),
              (r[1] as num).toInt(),
              r[2] as String,
              r[3] as String,
              categories: r.length > 4 ? r[4] as String : '',
              live: r.length > 5 && r[5] == 1,
            ),
        ],
    ];
    final map = (j['map'] as Map<String, dynamic>).map((k, v) => MapEntry(k, (v as num).toInt()));
    final sources = [
      for (final s in (j['sources'] as List? ?? const []).cast<Map<String, dynamic>>())
        EpgSource(s['url'] as String, s['ok'] as bool? ?? false, s['error'] as String?, (s['channels'] as num?)?.toInt() ?? 0,
            (s['programmes'] as num?)?.toInt() ?? 0),
    ];
    return Epg(chans, map, (j['programmes'] as num?)?.toInt() ?? 0, sources);
  }

  /// Builds the request for the Go core: unique playlist channels by EPG key.
  ///
  /// [maps] pins channels (by EPG key) to a channel id in a given source;
  /// sources in [mapOnly] are used for those pins only, never auto-matched.
  static String buildRequest(List<String> urls, List<Channel> channels,
      {List<({String key, String url, String id})> maps = const [], List<String> mapOnly = const []}) {
    final seen = <String>{};
    final refs = <Map<String, String>>[];
    for (final c in channels) {
      if (seen.add(c.epgKey)) refs.add({'k': c.epgKey, 'id': c.tvgId, 'n': c.tvgName.isNotEmpty ? c.tvgName : c.name});
    }
    return jsonEncode({
      'urls': urls,
      'channels': refs,
      'pastHours': 3,
      'futureHours': 36,
      'maps': [
        for (final m in maps) {'k': m.key, 'url': m.url, 'id': m.id},
      ],
      'mapOnly': mapOnly,
    });
  }
}

typedef GuideHit = ({Channel channel, Programme programme});

/// Guide search: programmes on [channels] whose title contains [query]
/// (case-insensitive) and that haven't ended at [nowSec]. Copies of a
/// channel (same guide, or same name apart from HD/FHD/4K) give one hit,
/// on the first such channel in [channels]. On now first, then by start.
List<GuideHit> searchGuide(Epg epg, List<Channel> channels, String query, int nowSec, {int limit = 200}) {
  final s = _GuideSearch(epg, channels, query, nowSec);
  if (s.q.isEmpty) return const [];
  s.run(null);
  return s.result(limit);
}

/// [searchGuide] in slices of a few milliseconds, letting frames render in
/// between, so typing on a slow TV stays smooth. Returns null if [cancelled]
/// turns true (a newer search started).
Future<List<GuideHit>?> searchGuideAsync(Epg epg, List<Channel> channels, String query, int nowSec,
    {int limit = 200, bool Function()? cancelled}) async {
  final s = _GuideSearch(epg, channels, query, nowSec);
  if (s.q.isEmpty) return const [];
  while (!s.done) {
    s.run(Stopwatch()..start());
    if (s.done) break;
    await Future<void>.delayed(Duration.zero);
    if (cancelled?.call() ?? false) return null;
  }
  return s.result(limit);
}

class _GuideSearch {
  _GuideSearch(this.epg, this.channels, String query, this.nowSec) : q = query.trim().toLowerCase();
  final Epg epg;
  final List<Channel> channels;
  final String q;
  final int nowSec;
  final _seenKeys = <String>{};
  final _seen = <String>{};
  final _hits = <GuideHit>[];
  int _i = 0;

  bool get done => _i >= channels.length;

  /// Searches channels until done, or (with [sw]) for about 6 ms.
  void run(Stopwatch? sw) {
    while (_i < channels.length) {
      final c = channels[_i++];
      if (_seenKeys.add(c.epgKey)) {
        String? base;
        for (final p in epg.range(c, nowSec, 1 << 40)) {
          if (p.title.toLowerCase().contains(q) && _seen.add('${base ??= _copyBase(c.name)}\u0000${p.start}\u0000${p.title}')) {
            _hits.add((channel: c, programme: p));
          }
        }
      }
      if (sw != null && (_i & 63) == 0 && sw.elapsedMicroseconds > 6000) return;
    }
  }

  List<GuideHit> result(int limit) {
    bool live(Programme p) => p.start <= nowSec;
    _hits.sort((a, b) {
      final la = live(a.programme), lb = live(b.programme);
      if (la != lb) return la ? -1 : 1;
      return a.programme.start.compareTo(b.programme.start);
    });
    return _hits.length > limit ? _hits.sublist(0, limit) : _hits;
  }
}

final _quality = RegExp(r'\b(uhd|fhd|hd|sd|4k|hevc|h265|raw|backup|\d{3,4}p)\b|[^a-z0-9 ]', caseSensitive: false);

String _copyBase(String name) => name.toLowerCase().replaceAll(_quality, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "On now · 8:00 PM–10:00 PM", "9:00 PM–10:00 PM" (today) or "Tue 9:00 PM–10:00 PM".
String whenLabel(Programme p, DateTime now) {
  final nowSec = now.millisecondsSinceEpoch ~/ 1000;
  if (p.start <= nowSec) return 'On now · ${timeRange(p)}';
  final s = p.startTime;
  final today = s.year == now.year && s.month == now.month && s.day == now.day;
  return today ? timeRange(p) : '${_weekdays[s.weekday - 1]} ${timeRange(p)}';
}

/// 12-hour clock, e.g. "9:05 PM".
String hhmm(DateTime t) {
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
}

String timeRange(Programme p) => '${hhmm(p.startTime)}–${hhmm(p.stopTime)}';

/// One <channel> of a guide source (for the favorites guide finder).
class GuideChannel {
  const GuideChannel(this.id, this.names);
  final String id;
  final List<String> names;
  String get label => names.isEmpty ? id : names.first;
}

/// Splits a user-entered list of URLs (newline, comma or space separated).
List<String> splitUrls(String s) =>
    s.split(RegExp(r'[\s,]+')).map((e) => e.trim()).where((e) => e.startsWith('http://') || e.startsWith('https://')).toList();

/// Hides credentials in text shown on screen: `user:pass@` and `password=` query values.
String redactUrl(String s) => s
    .replaceAllMapped(RegExp(r'(https?://[^/\s:@]+):[^@/\s]*@'), (m) => '${m[1]}:***@')
    .replaceAllMapped(RegExp(r'([?&](?:password|api_key)=)[^&\s"]*', caseSensitive: false), (m) => '${m[1]}***');
