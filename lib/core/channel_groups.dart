import 'm3u.dart';

/// Leaves only the live channel groups the user wants: US, UK, Canada and
/// Italy ("US| NEWS", "IT| SPORT HD/4K"), and the Christmas group. Providers
/// send no country, so this goes by the code the group's name starts with.
abstract final class ChannelGroups {
  static final _country = RegExp(r'^\s*(US|UK|CA|IT)\s*[|:]', caseSensitive: false);
  static final _christmas = RegExp(r'^\s*CS\s*[|:]\s*CHRISTMAS\b', caseSensitive: false);

  /// The provider files Ukraine's channels under UK.
  static final _ukraine = RegExp(r'^\s*UK\s*[|:]\s*UKRAIN', caseSensitive: false);

  static bool wanted(String group) => _country.hasMatch(group) && !_ukraine.hasMatch(group) || _christmas.hasMatch(group);

  /// [all] without the other groups. Channels in [keep] (Channel.favKey:
  /// starred, or assigned to a restricted profile one by one) stay, but
  /// without their group, so it isn't listed. Channels that have no group stay.
  static Playlist filter(Playlist all, Set<String> keep) {
    final ok = {for (final g in all.groups) g: wanted(g)};
    // Another provider may name its groups differently: better too much than
    // an empty list.
    if (!ok.containsValue(true)) return all;
    return Playlist([
      for (final c in all.channels)
        if (ok[c.group] ?? true) c else if (keep.contains(c.favKey)) c.withoutGroup(),
    ], epgUrls: all.epgUrls);
  }
}
