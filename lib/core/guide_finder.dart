import 'epg.dart';

/// Free public XMLTV guides offered when correcting a channel's guide.
/// All are fetched through the VPN like everything else.
class PublicGuide {
  const PublicGuide(this.label, this.url, this.note, {this.searchOnly = false});
  final String label, url, note;

  /// Too big to be a whole guide: only offered when correcting one channel by
  /// hand (never by "Find automatically"). Its programmes are fetched only for
  /// the channels pinned to it (the Go core's pin-only scan).
  final bool searchOnly;
}

/// epgshare01's merge of every source it has (all countries, ~28,000
/// channels). The channel list sits at the start of the file, so searching
/// it downloads only a few MB; the whole file is ~200 MB.
const allSourcesGuide = PublicGuide(
  'Everything (epgshare01, all countries)',
  'https://epgshare01.online/epgshare01/epg_ripper_ALL_SOURCES1.xml.gz',
  'Search only · ~28,000 channels · channels picked here download the full ~200 MB file every ~12 h',
  searchOnly: true,
);

const publicGuides = <PublicGuide>[
  allSourcesGuide,
  PublicGuide('Pluto TV (US)', 'https://i.mjh.nz/PlutoTV/us.xml.gz', 'Free streaming channels · ~1 MB'),
  PublicGuide('Samsung TV Plus (US)', 'https://i.mjh.nz/SamsungTVPlus/us.xml.gz', 'Free streaming channels · ~0.5 MB'),
  PublicGuide('Plex (US)', 'https://i.mjh.nz/Plex/us.xml.gz', 'Free streaming channels · ~2.4 MB'),
  PublicGuide('PBS', 'https://i.mjh.nz/PBS/all.xml.gz', 'PBS stations and channels · ~0.5 MB'),
  PublicGuide('US channels', 'https://epgshare01.online/epgshare01/epg_ripper_US2.xml.gz', 'Cable & national networks · ~7 MB'),
  PublicGuide('US channels (epg.pw)', 'https://epg.pw/xmltv/epg_US.xml.gz', 'Second US cable & network source · ~22 MB'),
  PublicGuide('US sports', 'https://epgshare01.online/epgshare01/epg_ripper_US_SPORTS1.xml.gz', 'Sports networks · ~1 MB'),
  PublicGuide('US local stations', 'https://epgshare01.online/epgshare01/epg_ripper_US_LOCALS1.xml.gz',
      'Local broadcast stations by call sign (WNET, WCBS…) · ~60 MB'),
  PublicGuide('UK channels', 'https://epgshare01.online/epgshare01/epg_ripper_UK1.xml.gz', 'UK broadcast & cable channels · ~3 MB'),
];

final _prefix = RegExp(r'^[^:|]{1,8}[:|]\s*');
final _tokenSplit = RegExp(r'[^a-z0-9]+');

/// US call sign with optional digital suffix: WNET, WNET-DT, WNETDT, KTLA-TV.
final _callSign = RegExp(r'\b([WK][A-Z]{3})(?:-?(?:DT|TV|LD|CD|CA)\d*)?\b');

/// Words that say nothing about which channel it is.
const _noise = {
  'hd', 'fhd', 'uhd', 'sd', '4k', 'hevc', 'raw', 'us', 'usa', 'tv', 'the', 'channel', 'a3', 'ny', 'live', 'east', 'feed', //
  'and', 'of', 'network',
};
const _callSignStop = {'KIDS', 'KING', 'KISS', 'WILD', 'WEST', 'WORK', 'WEEK', 'WITH', 'WHAT', 'WHEN', 'WIRE', 'WAVE', 'WIND'};

/// Strips modifier letters such as superscript "ᴿᴬᵂ" (Unicode Lm) that some
/// providers append as tags.
String _stripModifiers(String s) => String.fromCharCodes(
    s.runes.where((r) => !(r >= 0x02B0 && r <= 0x02FF) && !(r >= 0x1D2C && r <= 0x1D7F) && !(r >= 0x2070 && r <= 0x209F)));

/// Human-friendly search text for a provider channel name:
/// "PRIME: PBS ANTIQUES ROADSHOW ᴿᴬᵂ" -> "PBS ANTIQUES ROADSHOW".
String cleanChannelName(String name) => _stripModifiers(name).replaceFirst(_prefix, '').trim();

Set<String> _tokens(String s) =>
    cleanChannelName(s).toLowerCase().split(_tokenSplit).where((t) => t.isNotEmpty && !_noise.contains(t)).toSet();

Set<String> _calls(String s) => {
      for (final m in _callSign.allMatches(s))
        if (!_callSignStop.contains(m[1])) m[1]!,
    };

/// Tokens of the playlist channel being matched, computed once per search.
class _Target {
  _Target(String channelName)
      : tokens = _tokens(channelName),
        calls = _calls(channelName);
  final Set<String> tokens, calls;
  late final String joined = tokens.join();
}

/// Similarity 0..1 between a playlist channel name and a guide channel.
double matchScore(String channelName, GuideChannel g) => _score(_Target(channelName), g);

double _score(_Target t, GuideChannel g) {
  final a = t.tokens;
  if (a.isEmpty) return 0;
  var best = 0.0;
  for (final n in g.names.isEmpty ? [g.id] : g.names) {
    final b = _tokens(n);
    if (b.isEmpty) continue;
    final common = a.intersection(b).length;
    var s = 2 * common / (a.length + b.length);
    if (t.joined == b.join()) s = 1;
    // A shared call sign identifies a local station on its own.
    if (t.calls.isNotEmpty && t.calls.intersection(_calls(n)).isNotEmpty) s = (s + 0.6).clamp(0.85, 1).toDouble();
    if (s > best) best = s;
  }
  return best;
}

/// Ranks [channels] for [channelName], best first. With a [query], only
/// channels whose name or id contains it are kept.
List<(GuideChannel, double)> rankGuideChannels(String channelName, List<GuideChannel> channels, {String query = '', int limit = 200}) {
  final q = query.trim().toLowerCase();
  final t = _Target(channelName);
  final scored = <(GuideChannel, double)>[];
  for (final g in channels) {
    if (q.isNotEmpty && !g.id.toLowerCase().contains(q) && !g.names.any((n) => n.toLowerCase().contains(q))) continue;
    final s = _score(t, g);
    if (q.isEmpty && s == 0) continue;
    scored.add((g, s));
  }
  scored.sort((x, y) => y.$2.compareTo(x.$2));
  return scored.length > limit ? scored.sublist(0, limit) : scored;
}

/// The single confident match for auto-find, or null. Requires a strong
/// score and a clear lead over the runner-up so it never guesses.
GuideChannel? confidentMatch(String channelName, List<GuideChannel> channels) {
  final r = rankGuideChannels(channelName, channels, limit: 2);
  if (r.isEmpty || r.first.$2 < 0.8) return null;
  if (r.length > 1 && r[1].$2 >= r.first.$2 - 0.1) return null;
  return r.first.$1;
}
