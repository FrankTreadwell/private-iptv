import 'dart:convert';

import 'm3u.dart';
import 'settings_store.dart';

/// Xtream Codes "player_api.php" client logic. This is what TiviMate, IPTV
/// Smarters etc. use; many providers now block the plain get.php M3U download
/// (often with a non-standard HTTP 884) but keep this API working.
///
/// Everything here is pure (no I/O): the controller fetches through the VPN
/// gateway and hands the bodies in, so it can run inside an isolate.
class Xtream {
  Xtream(this.base, this.user, this.pass);

  /// e.g. http://provider.example:8080 (see Settings.normalizeServer).
  final String base;
  final String user, pass;

  /// The API behind [s]: a provider login, or a get.php link. Null for a
  /// plain M3U link (or incomplete settings).
  static Xtream? of(Settings s) {
    if (s.source != PlaylistSource.login) return fromM3uUrl(s.playlistUrl);
    if (s.effectivePlaylistUrl.isEmpty) return null;
    return Xtream(Settings.normalizeServer(s.iptvServer), s.iptvUser, s.iptvPass);
  }

  /// Recognises an Xtream playlist link
  /// (http://host:port/get.php?username=U&password=P&...) so it can be loaded
  /// through the API instead, which providers block far less often.
  static Xtream? fromM3uUrl(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null || !u.path.endsWith('/get.php')) return null;
    final user = u.queryParameters['username'], pass = u.queryParameters['password'];
    if (user == null || user.isEmpty || pass == null || pass.isEmpty) return null;
    final dir = u.path.substring(0, u.path.length - '/get.php'.length);
    return Xtream('${u.scheme}://${u.authority}$dir', user, pass);
  }

  String _api([Map<String, String> extra = const {}]) =>
      '$base/player_api.php?${Uri(queryParameters: {'username': user, 'password': pass, ...extra}).query}';

  String get authUrl => _api();
  String get categoriesUrl => _api({'action': 'get_live_categories'});
  String get streamsUrl => _api({'action': 'get_live_streams'});
  String get vodCategoriesUrl => _api({'action': 'get_vod_categories'});
  String get vodStreamsUrl => _api({'action': 'get_vod_streams'});
  String get seriesCategoriesUrl => _api({'action': 'get_series_categories'});
  String get seriesUrl => _api({'action': 'get_series'});
  String vodInfoUrl(String id) => _api({'action': 'get_vod_info', 'vod_id': id});
  String seriesInfoUrl(String id) => _api({'action': 'get_series_info', 'series_id': id});
  String get xmltvUrl => '$base/xmltv.php?${Uri(queryParameters: {'username': user, 'password': pass}).query}';

  String streamUrl(Object id, String ext) => '$base/live/${Uri.encodeComponent(user)}/${Uri.encodeComponent(pass)}/$id.$ext';

  /// On-demand files; [ext] is the title's own container ("mp4", "mkv").
  String movieUrl(String id, String ext) => _file('movie', id, ext);
  String episodeUrl(String id, String ext) => _file('series', id, ext);
  String _file(String kind, String id, String ext) =>
      '$base/$kind/${Uri.encodeComponent(user)}/${Uri.encodeComponent(pass)}/${Uri.encodeComponent(id)}.${ext.isEmpty ? 'mp4' : Uri.encodeComponent(ext)}';

  /// Validates the login response. Returns the stream container to use
  /// ("ts" preferred, "m3u8" if that is all the account allows).
  /// Throws a [StateError] with a user-readable message on failure.
  static String checkAuth(String body) {
    final Object? j;
    try {
      j = jsonDecode(body);
    } catch (_) {
      throw const XtreamNotApi();
    }
    if (j is! Map || j['user_info'] is! Map) {
      throw StateError('The provider rejected the IPTV username or password.');
    }
    final ui = j['user_info'] as Map;
    if ('${ui['auth']}' != '1') throw StateError('The provider rejected the IPTV username or password.');
    final status = '${ui['status'] ?? 'Active'}';
    if (status.toLowerCase() != 'active') throw StateError('IPTV account status: $status');
    final exp = int.tryParse('${ui['exp_date'] ?? ''}');
    if (exp != null && exp > 0 && DateTime.fromMillisecondsSinceEpoch(exp * 1000).isBefore(DateTime.now())) {
      throw StateError('Your IPTV subscription has expired.');
    }
    final formats = (ui['allowed_output_formats'] as List?)?.map((e) => '$e').toList() ?? const [];
    if (formats.isEmpty || formats.contains('ts')) return 'ts';
    return formats.contains('m3u8') ? 'm3u8' : formats.first;
  }

  /// Number of entries that have [idKey] in an API list, or null when the
  /// answer isn't such a list (an error page, a login object, ...).
  static int? countItems(String body, String idKey) {
    final Object? raw;
    try {
      raw = jsonDecode(body);
    } catch (_) {
      return null;
    }
    // Some panels send an object keyed by number instead of a list.
    final items = raw is List ? raw : (raw is Map ? raw.values.toList() : null);
    if (items == null) return null;
    final n = items.where((e) => e is Map && e[idKey] != null).length;
    return n == 0 && items.isNotEmpty ? null : n;
  }

  /// Builds the channel list from get_live_categories + get_live_streams.
  Playlist buildPlaylist(String categoriesBody, String streamsBody, String ext) {
    final cats = <String, String>{};
    try {
      for (final c in jsonDecode(categoriesBody) as List) {
        if (c is Map) cats['${c['category_id']}'] = '${c['category_name'] ?? ''}';
      }
    } catch (_) {
      // Categories are cosmetic; continue without groups.
    }
    final Object? raw = jsonDecode(streamsBody);
    final list = raw is List ? raw : (raw is Map ? raw.values.toList() : const []);
    final streams = [
      for (final s in list)
        if (s is Map && s['stream_id'] != null) s,
    ];
    // Provider order ("num") is what users expect to see.
    streams.sort((a, b) => (int.tryParse('${a['num']}') ?? 1 << 30).compareTo(int.tryParse('${b['num']}') ?? 1 << 30));
    final channels = <Channel>[];
    for (final s in streams) {
      final name = '${s['name'] ?? ''}'.trim();
      channels.add(Channel(
        index: channels.length,
        name: name.isEmpty ? 'Channel ${s['stream_id']}' : name,
        url: streamUrl(s['stream_id'] as Object, ext),
        group: cats['${s['category_id']}'] ?? '',
        logo: '${s['stream_icon'] ?? ''}',
        tvgId: '${s['epg_channel_id'] ?? ''}'.trim(),
        tvgName: name,
      ));
    }
    return Playlist(channels, epgUrls: [xmltvUrl]);
  }
}

/// The server answered, but not with Xtream API JSON.
class XtreamNotApi implements Exception {
  const XtreamNotApi();

  @override
  String toString() => 'Provider did not return Xtream API data. Check the server URL, '
      'or use "M3U link" if your provider only gives a playlist link.';
}
