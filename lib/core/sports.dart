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

/// Parses off the UI isolate. A separate function on purpose: a closure made
/// inside [loadGames] would also capture [fetch] (and through it the screen's
/// state), which can't be sent to another isolate.
Future<List<Game>> _parseInIsolate(String body, League league) => Isolate.run(() => parseScoreboard(body, league));

/// Loads every league's games for [day]. [fetch] gets a URL through the VPN
/// (returns the body). Leagues that fail are left out; if every one fails,
/// the first error is thrown so the screen can say why.
Future<List<Game>> loadGames(DateTime day, Future<String> Function(String url) fetch) async {
  Object? firstError;
  var failed = 0;
  final results = await Future.wait(kLeagues.map((l) async {
    try {
      return await _parseInIsolate(await fetch(l.scoreboardUrl(day)), l);
    } catch (e) {
      firstError ??= e;
      failed++;
      return <Game>[];
    }
  }));
  if (failed == kLeagues.length && firstError != null) throw firstError!;
  final games = [for (final r in results) ...r];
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

/// Lowercase words, accents folded, quality tags dropped.
List<String> _words(String s) {
  const fold = {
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
  final b = StringBuffer();
  for (final ch in s.toLowerCase().split('')) {
    b.write(fold[ch] ?? ch);
  }
  return b.toString().split(RegExp(r'[^a-z0-9+]+')).where((w) => w.isNotEmpty).toList();
}

const _quality = {'hd', 'fhd', 'uhd', 'sd', '4k', 'hevc', 'h265', '1080p', '720p', '1080', '720', '60fps', '50fps', 'raw', 'backup', 'east', 'e'};

/// A channel's name without its country prefix or quality tags, as words.
List<String> _baseWords(Channel c) {
  var n = c.name;
  final i = n.indexOf(RegExp(r'[:|]'));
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

/// Index of the playlist for matching, built once per playlist.
class ChannelIndex {
  ChannelIndex(this.channels) {
    for (var i = 0; i < channels.length; i++) {
      final c = channels[i];
      if (_notLive.hasMatch(c.name)) continue;
      final w = _baseWords(c);
      if (w.isEmpty) continue;
      (_byName[w.join(' ')] ??= []).add(c);
      // Event channels: "NBA 03: Lakers vs Celtics", "ESPN+ 12 - Arsenal v Spurs".
      if (RegExp(r'\b(vs?|at|@|x)\b').hasMatch(w.join(' '))) _eventish.add((c, ' ${w.join(' ')} '));
    }
    for (var i = 0; i < channels.length; i++) {
      _order[channels[i]] = i;
    }
  }

  final List<Channel> channels;
  final _byName = <String, List<Channel>>{};
  final _eventish = <(Channel, String)>[];
  final _order = <Channel, int>{};

  List<Channel> byNetwork(String network) {
    final key = _words(network).join(' ');
    final out = <Channel>[...?_byName[key]];
    for (final a in _networkAliases[key] ?? const <String>[]) {
      out.addAll(_byName[a] ?? const []);
    }
    return out;
  }
}

/// Guide programmes that look like sport, for one day, built once per guide.
class GuideIndex {
  GuideIndex(Epg epg, List<Channel> channels, DateTime from, DateTime to) {
    final f = from.millisecondsSinceEpoch ~/ 1000, t = to.millisecondsSinceEpoch ~/ 1000;
    final seen = <String>{};
    for (final c in channels) {
      for (final p in epg.range(c, f, t)) {
        if (p.categories.isEmpty && !_vsRe.hasMatch(p.title) && !_vsRe.hasMatch(p.desc)) continue;
        final text = ' ${_words('${p.title} ${p.desc}').join(' ')} ';
        if (seen.add('${c.url}@${p.start}')) _items.add((c, p, text));
      }
    }
  }

  static final _vsRe = RegExp(r'\s(vs\.?|v|at|@)\s', caseSensitive: false);
  final _items = <(Channel, Programme, String)>[];
}

/// The phrases a channel or listing must mention for a team: its short name
/// ("Lakers") or full name ("Los Angeles Lakers").
List<String> _teamPhrases(Team t) => {
      ' ${_words(t.short).join(' ')} ',
      ' ${_words(t.name).join(' ')} ',
      if (t.location.isNotEmpty) ' ${_words(t.location).join(' ')} ',
    }.where((p) => p.trim().length >= 3).toList();

bool _mentions(String text, Team t) => _teamPhrases(t).any(text.contains);

/// Order: favorites, then US/UK channels, then the rest.
int channelRank(Channel c, bool Function(Channel)? isFavorite) => isFavorite != null && isFavorite(c)
    ? 0
    : _usUk.hasMatch(c.name)
        ? 1
        : 2;

/// Fills [Game.channels] for every game: channels the guide lists the game
/// on, event channels named after it, and its TV networks. One per channel
/// (HD/SD copies of the same channel are folded together), favorites first,
/// then US/UK, then the rest.
void matchChannels(List<Game> games, ChannelIndex idx, GuideIndex? guide, {bool Function(Channel)? isFavorite}) {
  for (final g in games) {
    final strong = <Channel>[]; // guide listing or event channel: it's definitely on
    final network = <Channel>[]; // the network ESPN lists
    if (g.isMatchup) {
      for (final (c, text) in idx._eventish) {
        if (_mentions(text, g.away!) && _mentions(text, g.home!)) strong.add(c);
      }
      if (guide != null) {
        final s = g.start.millisecondsSinceEpoch ~/ 1000;
        for (final (c, p, text) in guide._items) {
          // Listing starts within ~2 h of kick-off and overlaps the game.
          if (p.start > s + 2 * 3600 || p.start < s - 2 * 3600 || p.stop <= s) continue;
          if (_mentions(text, g.away!) && _mentions(text, g.home!)) strong.add(c);
        }
      }
    }
    for (final n in g.networks) {
      network.addAll(idx.byNetwork(n));
    }
    // One entry per channel: fold "US: ESPN HD" / "US: ESPN FHD" / "US: ESPN".
    final picked = <String, Channel>{};
    final strength = <Channel, int>{};
    void add(Channel c, int s) {
      final region = _usUk.firstMatch(c.name)?.group(1)?.toLowerCase().replaceAll('usa', 'us') ?? '';
      final key = '$region|${_baseWords(c).join(' ')}';
      final prev = picked[key];
      if (prev == null) {
        picked[key] = c;
        strength[c] = s;
      } else if (isFavorite != null && isFavorite(c) && !isFavorite(prev)) {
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
    final list = picked.values.toList()
      ..sort((a, b) {
        var r = channelRank(a, isFavorite).compareTo(channelRank(b, isFavorite));
        if (r != 0) return r;
        r = strength[a]!.compareTo(strength[b]!);
        if (r != 0) return r;
        return (idx._order[a] ?? 0).compareTo(idx._order[b] ?? 0);
      });
    g.channels = list;
  }
}
