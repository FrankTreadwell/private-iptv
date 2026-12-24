class Channel {
  Channel({
    required this.index,
    required this.name,
    required this.url,
    this.group = '',
    this.logo = '',
    this.tvgId = '',
    this.tvgName = '',
    this.userAgent,
    this.referrer,
  })  : searchKey = name.toLowerCase(),
        epgKey = tvgId.isNotEmpty ? 'id:$tvgId' : 'n:${tvgName.isNotEmpty ? tvgName : name}';

  final int index;
  final String name, url, group, logo, tvgId, tvgName;
  final String? userAgent, referrer;
  final String searchKey;

  /// Key used to look this channel up in the guide.
  final String epgKey;

  /// Stable identity for favorites. Deliberately not the URL: stream URLs
  /// embed the IPTV password and change if it does.
  /// Built once: it's looked up for every row, sort and favorite check.
  late final String favKey = '$name\u0001$tvgId';

  Channel withoutGroup() =>
      Channel(index: index, name: name, url: url, logo: logo, tvgId: tvgId, tvgName: tvgName, userAgent: userAgent, referrer: referrer);
}

class Playlist {
  Playlist(this.channels, {this.epgUrls = const []}) : groups = _groups(channels);

  final List<Channel> channels;
  final List<String> groups;

  /// Guide URLs declared in the playlist header (url-tvg / x-tvg-url).
  final List<String> epgUrls;

  static List<String> _groups(List<Channel> cs) {
    final seen = <String>{};
    final out = <String>[];
    for (final c in cs) {
      if (c.group.isNotEmpty && seen.add(c.group)) out.add(c.group);
    }
    return out;
  }
}

final _attr = RegExp(r'([A-Za-z0-9_-]+)="([^"]*)"');

/// Parses an M3U / M3U8 (extended) channel list. Designed to be run inside
/// `Isolate.run` for large provider lists (100k+ entries).
Playlist parseM3u(String text) {
  final channels = <Channel>[];
  final epgUrls = <String>[];
  String? name, group, logo, tvgId, tvgName, ua, ref;
  String? lastGroup; // #EXTGRP applies until changed

  void reset() {
    name = group = logo = tvgId = tvgName = ua = ref = null;
  }

  int start = 0;
  final len = text.length;
  while (start < len) {
    var end = text.indexOf('\n', start);
    if (end < 0) end = len;
    var line = text.substring(start, end).trim();
    start = end + 1;
    if (line.isEmpty) continue;
    if (line.codeUnitAt(0) == 0xFEFF) line = line.substring(1);

    if (line.startsWith('#')) {
      if (line.startsWith('#EXTM3U')) {
        for (final m in _attr.allMatches(line)) {
          final k = m.group(1)!.toLowerCase();
          if (k == 'url-tvg' || k == 'x-tvg-url' || k == 'tvg-url') {
            for (final u in m.group(2)!.split(',')) {
              final t = u.trim();
              if (t.isNotEmpty && !epgUrls.contains(t)) epgUrls.add(t);
            }
          }
        }
      } else if (line.startsWith('#EXTINF:')) {
        reset();
        // Title is after the last comma that is outside quotes.
        var inQuote = false;
        var comma = -1;
        for (var i = 8; i < line.length; i++) {
          final c = line.codeUnitAt(i);
          if (c == 0x22) {
            inQuote = !inQuote;
          } else if (c == 0x2C && !inQuote) {
            comma = i;
          }
        }
        final attrs = comma >= 0 ? line.substring(8, comma) : line.substring(8);
        name = comma >= 0 ? line.substring(comma + 1).trim() : null;
        for (final m in _attr.allMatches(attrs)) {
          final v = m.group(2)!;
          switch (m.group(1)!.toLowerCase()) {
            case 'group-title':
              group = v;
            case 'tvg-logo':
              logo = v;
            case 'tvg-id':
              tvgId = v;
            case 'tvg-name':
              tvgName = v;
              if (name == null || name!.isEmpty) name = v;
            case 'http-user-agent':
            case 'user-agent':
              ua = v;
            case 'http-referrer':
            case 'referrer':
              ref = v;
          }
        }
      } else if (line.startsWith('#EXTGRP:')) {
        lastGroup = line.substring(8).trim();
      } else if (line.startsWith('#EXTVLCOPT:')) {
        final opt = line.substring(11);
        final eq = opt.indexOf('=');
        if (eq > 0) {
          final k = opt.substring(0, eq).trim().toLowerCase();
          final v = opt.substring(eq + 1).trim();
          if (k == 'http-user-agent') ua = v;
          if (k == 'http-referrer' || k == 'http-referer') ref = v;
        }
      }
      continue;
    }

    // URL line
    channels.add(Channel(
      index: channels.length,
      name: (name == null || name!.isEmpty) ? line : name!,
      url: line,
      group: group ?? lastGroup ?? '',
      logo: logo ?? '',
      tvgId: tvgId ?? '',
      tvgName: tvgName ?? '',
      userAgent: ua,
      referrer: ref,
    ));
    reset();
  }
  return Playlist(channels, epgUrls: epgUrls);
}
