import 'dart:convert';
import 'dart:isolate';

import 'epg.dart';
import 'm3u.dart';

// Sports hub data: the day's games come from ESPN's public scoreboard (one
// entry per game, so no duplicates), fetched through the VPN gateway like
// everything else. Each game is then matched to playlist channels by its TV
// networks, the guide and event-channel names.

/// A league read from ESPN's scoreboard.
class League {
  const League(this.path, this.short, this.sport);
  final String path; // ESPN path, e.g. "basketball/nba"
  final String short; // badge, e.g. "NBA"
  final String sport; // filter chip, e.g. "Basketball"

  String scoreboardUrl(DateTime day) =>
      'https://site.api.espn.com/apis/site/v2/sports/$path/scoreboard?limit=300&dates=${day.year}${_two(day.month)}${_two(day.day)}';
}

String _two(int n) => n.toString().padLeft(2, '0');

const kLeagues = <League>[
  League('football/nfl', 'NFL', 'Football'),
  League('football/college-football', 'NCAAF', 'Football'),
  League('basketball/nba', 'NBA', 'Basketball'),
  League('basketball/wnba', 'WNBA', 'Basketball'),
  League('basketball/mens-college-basketball', 'NCAAM', 'Basketball'),
  League('basketball/womens-college-basketball', 'NCAAW', 'Basketball'),
  League('baseball/mlb', 'MLB', 'Baseball'),
  League('hockey/nhl', 'NHL', 'Hockey'),
  League('soccer/eng.1', 'EPL', 'Soccer'),
  League('soccer/uefa.champions', 'UCL', 'Soccer'),
  League('soccer/uefa.europa', 'UEL', 'Soccer'),
  League('soccer/esp.1', 'LaLiga', 'Soccer'),
  League('soccer/ita.1', 'Serie A', 'Soccer'),
  League('soccer/ger.1', 'BUN', 'Soccer'),
  League('soccer/fra.1', 'L1', 'Soccer'),
  League('soccer/usa.1', 'MLS', 'Soccer'),
  League('soccer/mex.1', 'LMX', 'Soccer'),
  League('mma/ufc', 'UFC', 'MMA'),
  League('racing/f1', 'F1', 'Racing'),
];

/// Order of the sport filter chips.
const kSportOrder = ['Football', 'Basketball', 'Baseball', 'Hockey', 'Soccer', 'MMA', 'Racing'];

class Team {
  const Team(this.name, this.short, this.abbr, this.logo, this.color, this.score, [this.location = '']);
  final String name; // "Los Angeles Lakers"
  final String short; // "Lakers"
  final String location; // "Los Angeles" (college listings often use just this)
  final String abbr; // "LAL"
  final String logo; // URL ('' if none); load through the gateway
  final int? color; // 0xRRGGBB
  final String score; // '' before the game
}

enum GameState { pre, live, post }

class Game {
  Game({
    required this.id,
    required this.league,
    required this.start,
    required this.state,
    required this.status,
    required this.title,
    required this.away,
    required this.home,
    required this.networks,
  });

  final String id;
  final League league;
  final DateTime start; // local
  final GameState state;
  final String status; // "7:30 PM", "Q3 4:12", "Final"
  final String title; // "Lakers at Celtics" or an event name ("UFC 310")
  final Team? away, home; // null for events (fight cards, races)
  final List<String> networks; // TV networks, e.g. ["ESPN", "ABC"]

  /// Filled by [matchChannels].
  List<Channel> channels = const [];

  bool get isMatchup => away != null && home != null;
}

/// Parses one scoreboard response. Never throws on odd data: skips it.
List<Game> parseScoreboard(String body, League league) {
  final out = <Game>[];
  final j = jsonDecode(body);
  if (j is! Map) return out;
  for (final ev in (j['events'] as List? ?? const [])) {
    try {
      final g = _parseEvent(ev as Map, league);
      if (g != null) out.add(g);
    } catch (_) {}
  }
  return out;
}

Game? _parseEvent(Map ev, League league) {
  final date = DateTime.tryParse(ev['date'] as String? ?? '');
  if (date == null) return null;
  final type = (ev['status'] as Map?)?['type'] as Map? ?? const {};
  final state = switch (type['state']) { 'in' => GameState.live, 'post' => GameState.post, _ => GameState.pre };
  final comps = (ev['competitions'] as List? ?? const []).cast<Map>();
  final networks = <String>{};
  for (final c in comps) {
    for (final b in (c['broadcasts'] as List? ?? const []).cast<Map>()) {
      for (final n in (b['names'] as List? ?? const [])) {
        if (n is String && n.trim().isNotEmpty) networks.add(n.trim());
      }
    }
    for (final g in (c['geoBroadcasts'] as List? ?? const []).cast<Map>()) {
      final n = (g['media'] as Map?)?['shortName'];
      if (n is String && n.trim().isNotEmpty) networks.add(n.trim());
    }
  }
  Team? away, home;
  if (comps.length == 1) {
    for (final t in (comps.first['competitors'] as List? ?? const []).cast<Map>()) {
      final tm = t['team'] as Map?;
      if (tm == null) continue;
      final team = Team(
        tm['displayName'] as String? ?? '',
        tm['shortDisplayName'] as String? ?? tm['displayName'] as String? ?? '',
        tm['abbreviation'] as String? ?? '',
        tm['logo'] as String? ?? '',
        int.tryParse((tm['color'] as String? ?? '').replaceAll('#', ''), radix: 16),
        state == GameState.pre ? '' : (t['score']?.toString() ?? ''),
        tm['location'] as String? ?? '',
      );
      if (t['homeAway'] == 'home') {
        home = team;
      } else {
        away = team;
      }
    }
  }
  final local = date.toLocal();
  final matchup = away != null && home != null;
  final sep = league.sport == 'Soccer' ? 'v' : 'at';
  return Game(
    id: '${league.path}/${ev['id']}',
    league: league,
    start: local,
    state: state,
    status: state == GameState.pre ? hhmm(local) : (type['shortDetail'] as String? ?? ''),
    title: matchup ? '${away.short} $sep ${home.short}' : (ev['name'] as String? ?? ev['shortName'] as String? ?? ''),
    away: matchup ? away : null,
    home: matchup ? home : null,
    networks: networks.toList(),
  );
}


/// Parses every league's response in one background isolate. A top-level
/// function on purpose: a closure made inside [loadGames] would also capture
/// its `fetch` (and through it the screen's state), which can't be sent to
/// another isolate.
Future<List<List<Game>>> _parseAllInIsolate(List<(String, League)> bodies) => Isolate.run(() => [
      for (final (body, league) in bodies)
        () {
          try {
            return parseScoreboard(body, league);
          } catch (_) {
            return <Game>[];
          }
        }(),
    ]);

/// Loads every league's games for [day]. [fetch] gets a URL through the VPN
/// (returns the body). Leagues that fail are left out; if every one fails,
/// the first error is thrown so the screen can say why.
Future<List<Game>> loadGames(DateTime day, Future<String> Function(String url) fetch) async {
  Object? firstError;
  final bodies = await Future.wait(kLeagues.map((l) async {
    try {
      return await fetch(l.scoreboardUrl(day));
    } catch (e) {
      firstError ??= e;
      return null;
    }
  }));
  final ok = <(String, League)>[
    for (var i = 0; i < kLeagues.length; i++)
      if (bodies[i] case final b?) (b, kLeagues[i]),
  ];
  if (ok.isEmpty && firstError != null) throw firstError!;
  final games = [for (final r in await _parseAllInIsolate(ok)) ...r];
  games.sort((a, b) {
    final s = a.start.compareTo(b.start);
    return s != 0 ? s : a.title.compareTo(b.title);
  });
  return games;
}

// ---------------------------------------------------------------- channels

/// "US: ESPN", "UK | Sky Sports", "USA - Fox"…
final _usUk = RegExp(r'^\s*(us|usa|uk)\s*[:|\-]', caseSensitive: false);

/// Channels that carry a network's name but not its live feed.
final _notLive = RegExp(r'\b(replays?|24\s*/?\s*7|classics?|vault|encore|highlights|radio)\b', caseSensitive: false);

const _fold = {
  'á': 'a',
  'à': 'a',
  'â': 'a',
  'ä': 'a',
  'ã': 'a',
  'é': 'e',
  'è': 'e',
  'ê': 'e',
  'ë': 'e',
  'í': 'i',
  'ï': 'i',
  'ó': 'o',
  'ö': 'o',
  'ô': 'o',
  'õ': 'o',
  'ø': 'o',
  'ú': 'u',
  'ü': 'u',
  'ñ': 'n',
  'ç': 'c',
  'ß': 'ss'
};
/// Lowercase words (a-z, 0-9, +), accents folded, as " w1 w2 " (" " when
/// there are none). One pass over the text: this runs for every channel name
/// and sports listing, so it's kept cheap.
String _wordText(String s) {
  final b = StringBuffer(' ');
  var inWord = false;
  void put(int c) {
    if ((c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 43) {
      b.writeCharCode(c);
      inWord = true;
    } else if (inWord) {
      b.write(' ');
      inWord = false;
    }
  }

  for (final r in s.runes) {
    if (r < 128) {
      put(r >= 65 && r <= 90 ? r + 32 : r);
    } else {
      final f = _fold[String.fromCharCode(r).toLowerCase()];
      if (f == null) {
        put(32);
      } else {
        for (final c in f.codeUnits) {
          put(c);
        }
      }
    }
  }
  if (inWord) b.write(' ');
  return b.toString();
}

/// Lowercase words, accents folded.
List<String> _words(String s) {
  final t = _wordText(s).trim();
  return t.isEmpty ? <String>[] : t.split(' ');
}

const _quality = {'hd', 'fhd', 'uhd', 'sd', '4k', 'hevc', 'h265', '1080p', '720p', '1080', '720', '60fps', '50fps', 'raw', 'backup', 'east', 'e'};
final _prefixSep = RegExp(r'[:|]');

/// A channel's name without its country prefix or quality tags, as words.
List<String> _baseWords(String name) {
  var n = name;
  final i = n.indexOf(_prefixSep);
  if (i > 0 && i <= 8 && i < n.length - 1) n = n.substring(i + 1);
  final w = _words(n);
  while (w.isNotEmpty && _quality.contains(w.last)) {
    w.removeLast();
  }
  return w;
}

/// Network names as ESPN writes them -> how playlists name the channel.
const _networkAliases = <String, List<String>>{
  'fs1': ['fox sports 1'],
  'fs2': ['fox sports 2'],
  'cbssn': ['cbs sports network', 'cbs sports'],
  'nfl net': ['nfl network'],
  'mlb net': ['mlb network'],
  'nhl net': ['nhl network'],
  'nba tv': ['nbatv'],
  'usa net': ['usa network', 'usa'],
  'btn': ['big ten network', 'big ten'],
  'secn': ['sec network'],
  'accn': ['acc network'],
  'espn2': ['espn 2'],
  'espnu': ['espn u'],
  'trutv': ['tru tv'],
  'tnt': ['tnt usa'],
  'golf': ['golf channel'],
  'tsn': ['tsn1'],
  'sportsnet': ['sportsnet one', 'sn'],
};

final _eventRe = RegExp(r'\b(vs?|at|@|x)\b');

/// Index of the playlist for matching, by channel position.
class ChannelIndex {
  ChannelIndex(List<Channel> channels) : this.fromNames([for (final c in channels) c.name], channels);

  ChannelIndex.fromNames(this.names, [this.channels = const []]) : base = List.filled(names.length, '') {
    for (var i = 0; i < names.length; i++) {
      final w = _baseWords(names[i]);
      final key = w.join(' ');
      base[i] = key;
      if (key.isEmpty || _notLive.hasMatch(names[i])) continue;
      (_byName[key] ??= []).add(i);
      // Event channels: "NBA 03: Lakers vs Celtics", "ESPN+ 12 - Arsenal v Spurs".
      if (_eventRe.hasMatch(key)) {
        final e = _eventText.length;
        _eventIdx.add(i);
        _eventText.add(' $key ');
        for (final word in w.toSet()) {
          (_eventsByWord[word] ??= []).add(e);
        }
      }
    }
  }

  final List<String> names;

  /// The channels themselves (empty in the background isolate).
  final List<Channel> channels;

  /// Each channel's name without prefix or quality tags (folds HD/SD copies).
  final List<String> base;
  final _byName = <String, List<int>>{};
  final _eventIdx = <int>[];
  final _eventText = <String>[];
  final _eventsByWord = <String, List<int>>{};

  List<int> byNetwork(String network) {
    final key = _words(network).join(' ');
    final out = <int>[...?_byName[key]];
    for (final a in _networkAliases[key] ?? const <String>[]) {
      out.addAll(_byName[a] ?? const []);
    }
    return out;
  }

  /// Event channels whose name mentions both teams.
  Iterable<int> events(List<String> away, List<String> home) sync* {
    final cand = <int>{
      for (final p in away) ...?_eventsByWord[p.trim().split(' ').first],
    };
    for (final e in cand) {
      final text = _eventText[e];
      if (away.any(text.contains) && home.any(text.contains)) yield _eventIdx[e];
    }
  }
}

/// Guide listings that look like sport for one day window, by channel
/// position, sorted by start.
class GuideIndex {
  GuideIndex(Epg epg, List<Channel> channels, DateTime from, DateTime to)
      : this.fromParts(epg.keyMap, epg.sporty, [for (final c in channels) c.epgKey], from.millisecondsSinceEpoch ~/ 1000,
            to.millisecondsSinceEpoch ~/ 1000);

  GuideIndex.fromParts(Map<String, int> keyMap, List<List<Programme>> sporty, List<String> epgKeys, int from, int to) {
    final texts = <int, List<(int, int, String)>>{}; // guide channel -> its listings, words prepared once
    for (var i = 0; i < epgKeys.length; i++) {
      final g = keyMap[epgKeys[i]];
      if (g == null || sporty[g].isEmpty) continue;
      final ls = texts[g] ??= [
        for (final p in sporty[g])
          if (p.stop > from && p.start < to) (p.start, p.stop, _wordText('${p.title} ${p.desc}')),
      ];
      for (final (s, e, t) in ls) {
        _items.add((i, s, e, t));
      }
    }
    _items.sort((a, b) => a.$2.compareTo(b.$2));
  }

  final _items = <(int ch, int start, int stop, String text)>[];

  /// Listings starting within [lo, hi].
  Iterable<(int, int, int, String)> startingBetween(int lo, int hi) sync* {
    var a = 0, b = _items.length;
    while (a < b) {
      final m = (a + b) >> 1;
      if (_items[m].$2 < lo) {
        a = m + 1;
      } else {
        b = m;
      }
    }
    for (var i = a; i < _items.length && _items[i].$2 <= hi; i++) {
      yield _items[i];
    }
  }
}

/// The phrases a channel or listing must mention for a team: its short name
/// ("Lakers") or full name ("Los Angeles Lakers").
List<String> _teamPhrases(Team t) => {
      _wordText(t.short),
      _wordText(t.name),
      if (t.location.isNotEmpty) _wordText(t.location),
    }.where((p) => p.trim().length >= 3).toList();

int _rank(String name, bool fav) => fav
    ? 0
    : _usUk.hasMatch(name)
        ? 1
        : 2;

/// Order: favorites, then US/UK channels, then the rest.
int channelRank(Channel c, bool Function(Channel)? isFavorite) => _rank(c.name, isFavorite != null && isFavorite(c));

/// For every game, the positions of the channels it's on: channels the guide
/// lists the game on, event channels named after it, and its TV networks.
/// One per channel (HD/SD copies of the same channel are folded together),
/// favorites first, then US/UK, then the rest.
List<List<int>> matchIndices(List<Game> games, ChannelIndex idx, GuideIndex? guide, bool Function(int) isFav) {
  final out = <List<int>>[];
  for (final g in games) {
    final strong = <int>[]; // guide listing or event channel: it's definitely on
    final network = <int>[]; // the network ESPN lists
    if (g.isMatchup) {
      final away = _teamPhrases(g.away!), home = _teamPhrases(g.home!);
      if (away.isNotEmpty && home.isNotEmpty) {
        strong.addAll(idx.events(away, home));
        if (guide != null) {
          final s = g.start.millisecondsSinceEpoch ~/ 1000;
          // Listing starts within ~2 h of kick-off and overlaps the game.
          for (final (c, _, stop, text) in guide.startingBetween(s - 2 * 3600, s + 2 * 3600)) {
            if (stop > s && away.any(text.contains) && home.any(text.contains)) strong.add(c);
          }
        }
      }
    }
    for (final n in g.networks) {
      network.addAll(idx.byNetwork(n));
    }
    // One entry per channel: fold "US: ESPN HD" / "US: ESPN FHD" / "US: ESPN".
    final picked = <String, int>{};
    final strength = <int, int>{};
    void add(int c, int s) {
      final region = _usUk.firstMatch(idx.names[c])?.group(1)?.toLowerCase().replaceAll('usa', 'us') ?? '';
      final key = '$region|${idx.base[c]}';
      final prev = picked[key];
      if (prev == null) {
        picked[key] = c;
        strength[c] = s;
      } else if (prev != c && isFav(c) && !isFav(prev)) {
        picked[key] = c; // keep the one the user starred
        strength[c] = strength.remove(prev)!;
      }
    }

    for (final c in strong) {
      add(c, 0);
    }
    for (final c in network) {
      add(c, 1);
    }
    final rank = {for (final c in picked.values) c: _rank(idx.names[c], isFav(c))};
    out.add(picked.values.toList()
      ..sort((a, b) {
        var r = rank[a]!.compareTo(rank[b]!);
        if (r != 0) return r;
        r = strength[a]!.compareTo(strength[b]!);
        if (r != 0) return r;
        return a.compareTo(b);
      }));
  }
  return out;
}

/// Fills [Game.channels] for every game (see [matchIndices]). Runs on the
/// calling isolate; the Sports screen uses [matchInBackground].
void matchChannels(List<Game> games, ChannelIndex idx, GuideIndex? guide, {bool Function(Channel)? isFavorite}) {
  final cs = idx.channels;
  final res = matchIndices(games, idx, guide, (i) => isFavorite != null && isFavorite(cs[i]));
  for (var i = 0; i < games.length; i++) {
    games[i].channels = [for (final j in res[i]) cs[j]];
  }
}

/// The playlist as plain lists for [matchInBackground]: strings cross to the
/// isolate without being copied. Build once per playlist.
typedef ChannelKeys = ({List<String> names, List<String> favKeys, List<String> epgKeys});

ChannelKeys channelKeys(List<Channel> channels) => (
      names: [for (final c in channels) c.name],
      favKeys: [for (final c in channels) c.favKey],
      epgKeys: [for (final c in channels) c.epgKey],
    );

/// [matchIndices] for [games] on a background isolate, including building
/// the playlist and guide indexes. [from]/[to]: the guide window (unix s).
Future<List<List<int>>> matchInBackground(List<Game> games, ChannelKeys keys, Set<String> favorites, Epg? epg, int from, int to) {
  final keyMap = epg?.keyMap;
  final sporty = epg?.sporty;
  return _matchIsolate(games, keys, favorites, keyMap, sporty, from, to);
}

// Top-level so the isolate's closure captures only these arguments.
Future<List<List<int>>> _matchIsolate(List<Game> games, ChannelKeys keys, Set<String> favorites, Map<String, int>? keyMap,
        List<List<Programme>>? sporty, int from, int to) =>
    Isolate.run(() {
      final idx = ChannelIndex.fromNames(keys.names);
      final guide = keyMap == null || sporty == null ? null : GuideIndex.fromParts(keyMap, sporty, keys.epgKeys, from, to);
      return matchIndices(games, idx, guide, (i) => favorites.contains(keys.favKeys[i]));
    });
