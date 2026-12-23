import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'profiles.dart';
import 'secure_blob.dart';

export 'profiles.dart';

/// How the channel list is obtained.
enum PlaylistSource {
  /// A plain M3U URL (may embed http://user:pass@ credentials).
  m3u,

  /// Provider login: server + username + password (Xtream Codes style
  /// get.php / xmltv.php API, used by most IPTV providers).
  login,
}

/// The playlist part of [Settings], as edited by the UI.
class PlaylistSourceValue {
  const PlaylistSourceValue(this.source, this.m3uUrl, this.server, this.user, this.pass);
  final PlaylistSource source;
  final String m3uUrl, server, user, pass;
}

/// Credentials and settings, encrypted at rest (DPAPI on Windows,
/// Android Keystore on Android). See secure_blob.dart.
class Settings {
  Settings({
    this.username = '',
    this.password = '',
    this.region = 'auto',
    this.playlistUrl = '',
    this.remember = true,
    this.autoConnect = false,
    this.showLogos = true,
    this.epgUrl = '',
    this.usePlaylistEpg = true,
    List<String>? favorites,
    List<Profile>? profiles,
    Map<String, GuideMapping>? guideMaps,
    this.source = PlaylistSource.m3u,
    this.iptvServer = '',
    this.iptvUser = '',
    this.iptvPass = '',
  })  : profiles = profiles != null && profiles.isNotEmpty ? profiles : [Profile.main(favorites: favorites)],
        guideMaps = guideMaps ?? {};

  /// PIA credentials.
  String username, password;
  String region, playlistUrl;
  bool remember, autoConnect, showLogos;

  /// Additional XMLTV guide URL(s), newline/comma separated. Optional.
  String epgUrl;

  /// Also use guide URLs declared by the playlist (url-tvg header, or the
  /// provider's xmltv.php in login mode).
  bool usePlaylistEpg;

  /// Viewers (at least one, at least one admin). See profiles.dart.
  List<Profile> profiles;

  /// Device-local: the profile in use on this device. Never synced.
  String activeProfileId = '';

  /// Device-local: cities picked in Local stations (ids from locals.dart),
  /// and how far around them to look, in miles. Each device picks its own.
  List<String> localCities = [];
  int localRadius = 30;

  /// The profile in use. If the chosen one was deleted, falls back to the
  /// most limited profile until the app has asked who is watching (see
  /// activeProfileMissing), never quietly to an admin.
  Profile get activeProfile =>
      profileById(activeProfileId) ??
      (activeProfileId.isEmpty ? profiles.first : profiles.where((p) => p.restricted).firstOrNull ?? profiles.first);

  /// This device's profile was removed on the PC.
  bool get activeProfileMissing => activeProfileId.isNotEmpty && profileById(activeProfileId) == null;

  Profile? profileById(String id) => profiles.where((p) => p.id == id).firstOrNull;

  /// The UI asks who is watching when there is a choice to make (or a PIN
  /// to enter).
  bool get needsProfilePick => profiles.length > 1 || profiles.any((p) => p.hasPin);

  /// Favorite channels of the active profile, in the order they were added
  /// (see Channel.favKey).
  List<String> get favorites => activeProfile.favorites;
  set favorites(List<String> v) => activeProfile.favorites = v;

  /// Every profile's favorites (guide pins are fetched for all of them).
  Set<String> get allFavorites => {for (final p in profiles) ...p.favorites};

  /// PC: ids of favorite changes from devices already applied (newest last).
  /// Sent back so devices can drop them from their queue.
  List<String> appliedFavOps = [];

  /// Phone/TV, device-local: favorite changes not yet acknowledged by the PC.
  List<FavOp> pendingFavOps = [];

  static const _maxAppliedOps = 200;

  /// PC: applies favorite changes sent by a device. Returns true if
  /// anything changed (ops seen before are ignored).
  bool applyFavOps(List<FavOp> ops) {
    var changed = false;
    for (final op in ops) {
      if (appliedFavOps.contains(op.id)) continue;
      op.applyTo(profiles);
      appliedFavOps.add(op.id);
      changed = true; // even a no-op must be acknowledged
    }
    if (appliedFavOps.length > _maxAppliedOps) appliedFavOps = appliedFavOps.sublist(appliedFavOps.length - _maxAppliedOps);
    return changed;
  }

  /// Phone/TV: after a payload from the PC, forget the changes it has
  /// applied and replay the rest on top, so they don't flicker away.
  void reconcilePendingFavOps() {
    pendingFavOps.removeWhere((op) => appliedFavOps.contains(op.id) || profileById(op.profile) == null);
    for (final op in pendingFavOps) {
      op.applyTo(profiles);
    }
  }

  /// Guide channel chosen by the user for a favorite, keyed by Channel.favKey.
  Map<String, GuideMapping> guideMaps;

  PlaylistSource source;

  /// IPTV provider login (source == login).
  String iptvServer, iptvUser, iptvPass;

  /// "host:port" or "http://host:port/" -> "http://host:port" (no trailing slash).
  static String normalizeServer(String s) {
    var v = s.trim();
    if (v.isEmpty) return v;
    if (!v.contains('://')) v = 'http://$v';
    final u = Uri.tryParse(v);
    if (u == null) return v;
    // Users often paste a full get.php/player_api.php link; keep only the base.
    final segs = [...u.pathSegments.where((p) => p.isNotEmpty)];
    if (segs.isNotEmpty && segs.last.endsWith('.php')) segs.removeLast();
    final path = segs.isEmpty ? '' : '/${segs.join('/')}';
    return '${u.scheme}://${u.authority}$path';
  }

  bool get _loginComplete => iptvServer.isNotEmpty && iptvUser.isNotEmpty && iptvPass.isNotEmpty;

  /// The URL the channel list is downloaded from.
  String get effectivePlaylistUrl {
    if (source == PlaylistSource.m3u) return playlistUrl;
    if (!_loginComplete) return '';
    final q = Uri(queryParameters: {'username': iptvUser, 'password': iptvPass, 'type': 'm3u_plus', 'output': 'ts'}).query;
    return '${normalizeServer(iptvServer)}/get.php?$q';
  }

  /// Guide URL(s) the provider itself offers.
  List<String> get providerEpgUrls {
    if (source != PlaylistSource.login || !_loginComplete) return const [];
    final q = Uri(queryParameters: {'username': iptvUser, 'password': iptvPass}).query;
    return ['${normalizeServer(iptvServer)}/xmltv.php?$q'];
  }

  PlaylistSourceValue get sourceValue => PlaylistSourceValue(source, playlistUrl, iptvServer, iptvUser, iptvPass);

  void apply(PlaylistSourceValue v) {
    source = v.source;
    playlistUrl = v.m3uUrl;
    iptvServer = v.server;
    iptvUser = v.user;
    iptvPass = v.pass;
  }

  bool get complete => username.isNotEmpty && password.isNotEmpty && effectivePlaylistUrl.isNotEmpty;

  /// Device-local sync state (PC: server key + approved phones; phone: its
  /// key + the PC it pairs with). Opaque JSON, never part of the payload.
  String syncState = '';

  /// Phone/TV: the settings it had before the PC last changed them (sync
  /// payload JSON). A safety net; also offered to the PC for restoring.
  String backupPayload = '';

  /// Copies what belongs to this device only (never part of the payload).
  void copyDeviceLocalFrom(Settings o) {
    syncState = o.syncState;
    activeProfileId = o.activeProfileId;
    pendingFavOps = o.pendingFavOps;
    localCities = o.localCities;
    localRadius = o.localRadius;
    tmdbKey = o.tmdbKey;
  }

  /// PC only: the key for looking up movie genres (tmdb.dart). Devices get
  /// the finished genres instead.
  String tmdbKey = '';

  /// What the PC sends to the phone: everything the user configures.
  Map<String, Object?> toSyncPayload() => {
        'v': 2,
        'pia_user': username,
        'pia_pass': password,
        'region': region,
        'source': source.name,
        'playlist_url': playlistUrl,
        'iptv_server': iptvServer,
        'iptv_user': iptvUser,
        'iptv_pass': iptvPass,
        'epg_url': epgUrl,
        'use_playlist_epg': usePlaylistEpg,
        'show_logos': showLogos,
        // Older app versions only know one favorites list.
        'favorites': profiles.firstWhere((p) => !p.restricted, orElse: () => profiles.first).favorites,
        'profiles': [for (final p in profiles) p.toJson()],
        'fav_ops_applied': appliedFavOps,
        'guide_maps': guideMaps.map((k, v) => MapEntry(k, v.toJson())),
      };

  /// Applies a payload from the PC (phone side). PIA credentials are kept
  /// when the PC has none in memory (e.g. it was started without "remember").
  void applySyncPayload(Map<String, dynamic> p) {
    final u = p['pia_user'] as String? ?? '', pw = p['pia_pass'] as String? ?? '';
    if (u.isNotEmpty && pw.isNotEmpty) {
      username = u;
      password = pw;
    }
    region = p['region'] as String? ?? region;
    source = p['source'] == 'login' ? PlaylistSource.login : PlaylistSource.m3u;
    playlistUrl = p['playlist_url'] as String? ?? '';
    iptvServer = p['iptv_server'] as String? ?? '';
    iptvUser = p['iptv_user'] as String? ?? '';
    iptvPass = p['iptv_pass'] as String? ?? '';
    epgUrl = p['epg_url'] as String? ?? '';
    usePlaylistEpg = p['use_playlist_epg'] as bool? ?? true;
    showLogos = p['show_logos'] as bool? ?? true;
    profiles = Profile.decodeAll(p['profiles'], legacyFavorites: (p['favorites'] as List?)?.whereType<String>().toList());
    appliedFavOps = (p['fav_ops_applied'] as List?)?.whereType<String>().toList() ?? [];
    guideMaps = GuideMapping.decodeAll(p['guide_maps']);
    remember = true; // the phone keeps the last settings so it works while the PC is off
    autoConnect = true;
  }

  /// Fingerprints of the parts whose change needs different reactions.
  String get vpnFingerprint => jsonEncode([username, password, region]);
  String get playlistFingerprint => jsonEncode([source.name, playlistUrl, iptvServer, iptvUser, iptvPass]);
  String get guideFingerprint => jsonEncode([epgUrl, usePlaylistEpg, allFavorites.toList()..sort(), guideMaps.map((k, v) => MapEntry(k, v.toJson()))]);
}

class SettingsStore {
  static Future<Settings> load() async {
    try {
      final raw = await SecureBlob.instance.read();
      if (raw == null) return Settings();
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return Settings(
        username: m['pia_user'] as String? ?? '',
        password: m['pia_pass'] as String? ?? '',
        region: m['region'] as String? ?? 'auto',
        playlistUrl: m['playlist_url'] as String? ?? '',
        remember: m['remember'] as bool? ?? true,
        autoConnect: m['auto_connect'] as bool? ?? false,
        showLogos: m['show_logos'] as bool? ?? true,
        epgUrl: m['epg_url'] as String? ?? '',
        usePlaylistEpg: m['use_playlist_epg'] as bool? ?? true,
        profiles: Profile.decodeAll(m['profiles'], legacyFavorites: (m['favorites'] as List?)?.whereType<String>().toList()),
        guideMaps: GuideMapping.decodeAll(m['guide_maps']),
        source: m['source'] == 'login' ? PlaylistSource.login : PlaylistSource.m3u,
        iptvServer: m['iptv_server'] as String? ?? '',
        iptvUser: m['iptv_user'] as String? ?? '',
        iptvPass: m['iptv_pass'] as String? ?? '',
      )
        ..syncState = m['sync_state'] as String? ?? ''
        ..tmdbKey = m['tmdb_key'] as String? ?? ''
        ..backupPayload = m['backup_payload'] as String? ?? ''
        ..activeProfileId = m['active_profile'] as String? ?? ''
        ..localCities = (m['local_cities'] as List?)?.whereType<String>().toList() ?? []
        ..localRadius = (m['local_radius'] as num?)?.toInt() ?? 30
        ..appliedFavOps = (m['fav_ops_applied'] as List?)?.whereType<String>().toList() ?? []
        ..pendingFavOps = FavOp.decodeAll(m['pending_fav_ops']);
    } catch (_) {
      return Settings();
    }
  }

  /// Called after every save (the PC publishes the new settings to phones).
  static void Function(Settings s)? onSaved;

  static Future<void> save(Settings s) async {
    await _guarded(s);
    onSaved?.call(s);
  }

  /// Saves without notifying (used for device-local sync state).
  static Future<void> saveQuietly(Settings s) => _guarded(s);

  /// Last save failure (null when the latest save worked). Shown in the UI:
  /// a failed save must never go unnoticed again.
  static final saveError = ValueNotifier<String?>(null);

  static Future<void> _guarded(Settings s) async {
    try {
      await _write(s);
      saveError.value = null;
    } catch (e) {
      saveError.value = 'Settings could not be saved: $e';
    }
  }

  static Future<void> _write(Settings s) async {
    await SecureBlob.instance.write(jsonEncode({
      'sync_state': s.syncState,
      if (s.tmdbKey.isNotEmpty) 'tmdb_key': s.tmdbKey,
      if (s.backupPayload.isNotEmpty) 'backup_payload': s.backupPayload,
      'region': s.region,
      // Playlist settings are always kept (like the M3U URL, which usually
      // embeds the provider login anyway); the whole blob is OS-encrypted.
      'playlist_url': s.playlistUrl,
      'source': s.source.name,
      'iptv_server': s.iptvServer,
      'iptv_user': s.iptvUser,
      'iptv_pass': s.iptvPass,
      'remember': s.remember,
      'auto_connect': s.autoConnect && s.remember,
      'show_logos': s.showLogos,
      'epg_url': s.epgUrl,
      'use_playlist_epg': s.usePlaylistEpg,
      'profiles': [for (final p in s.profiles) p.toJson()],
      'favorites': s.profiles.firstWhere((p) => !p.restricted, orElse: () => s.profiles.first).favorites, // older versions
      'active_profile': s.activeProfileId,
      if (s.localCities.isNotEmpty) 'local_cities': s.localCities,
      if (s.localRadius != 30) 'local_radius': s.localRadius,
      if (s.appliedFavOps.isNotEmpty) 'fav_ops_applied': s.appliedFavOps,
      if (s.pendingFavOps.isNotEmpty) 'pending_fav_ops': [for (final op in s.pendingFavOps) op.toJson()],
      'guide_maps': s.guideMaps.map((k, v) => MapEntry(k, v.toJson())),
      if (s.remember) 'pia_user': s.username,
      if (s.remember) 'pia_pass': s.password,
    }));
  }
}

/// A favorite's guide pinned to a channel in a specific guide source.
class GuideMapping {
  const GuideMapping({required this.url, required this.id, required this.name});
  final String url, id, name;

  Map<String, String> toJson() => {'url': url, 'id': id, 'name': name};

  static Map<String, GuideMapping> decodeAll(Object? raw) {
    final out = <String, GuideMapping>{};
    if (raw is! Map) return out;
    raw.forEach((k, v) {
      if (v is Map && v['url'] is String && v['id'] is String) {
        out['$k'] = GuideMapping(url: v['url'] as String, id: v['id'] as String, name: v['name'] as String? ?? v['id'] as String);
      }
    });
    return out;
  }
}
