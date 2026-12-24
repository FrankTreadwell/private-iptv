import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'channel_groups.dart';
import 'epg.dart';
import 'favorites_carry_over.dart';
import 'gateway.dart';
import 'm3u.dart';
import 'on_demand.dart';
import 'settings_store.dart';
import 'vpn_core.dart';
import 'sync_controller.dart';
import 'xtream.dart';

/// App-wide state: VPN status (polled from the Go core), gateway, playlist.
class AppController extends ChangeNotifier {
  AppController._();
  static final AppController instance = AppController._();

  Settings settings = Settings();
  VpnStatus vpn = VpnStatus.disconnected;
  Gateway? gateway;
  Playlist? playlist;
  Epg? epg;
  bool epgLoading = false;
  String? epgError;
  Timer? _epgRefresh;
  bool busy = false;
  String? busyText;
  String? error;
  Timer? _poll;

  /// True only when the tunnel is verified and healthy. Playback is gated on this.
  bool get vpnUp => vpn.healthy && gateway != null && gateway!.isValid;

  /// PC: serves settings to phones. Phone: receives them. (null in tests)
  PcSyncServer? pcSync;
  PhoneSyncClient? phoneSync;

  /// On the phone everything is configured on the PC; local edits are off.
  bool get managedByPc => phoneSync != null;

  Future<void> init() async {
    settings = await SettingsStore.load();
    if (Platform.isWindows) {
      pcSync = PcSyncServer(this)..start();
    } else if (Platform.isAndroid) {
      phoneSync = PhoneSyncClient(this)..start();
    }
    notifyListeners();
  }

  /// Phone: applies settings pushed by the PC, doing only what the change
  /// needs (reconnect VPN, reload channels, or just reload the guide).
  Future<void> applyRemoteSettings(Map<String, dynamic> payload) => _applyPayload(payload, publish: false);

  /// PC: take over a setup a phone/TV still holds (after the PC lost its own),
  /// save it and send it to every device.
  Future<void> adoptSettings(Map<String, dynamic> payload) => _applyPayload(payload, publish: true);

  Future<void> _applyPayload(Map<String, dynamic> payload, {required bool publish}) async {
    final old = settings;
    final oldPayload = jsonEncode(old.toSyncPayload());
    final next = Settings(username: old.username, password: old.password)
      ..copyDeviceLocalFrom(old)
      // Safety net: remember what this device had before it was changed
      // (only a real, different setup; never overwrite it with an empty one).
      ..backupPayload = old.complete && oldPayload != jsonEncode(payload) ? oldPayload : old.backupPayload
      ..applySyncPayload(payload);
    if (publish) {
      next.autoConnect = old.autoConnect; // keep the PC's own launch preference
      next.pendingFavOps = [];
    } else {
      next.reconcilePendingFavOps(); // keep this device's unacknowledged star changes
    }
    _profileRev++;
    settings = next;
    await (publish ? SettingsStore.save(next) : SettingsStore.saveQuietly(next));
    notifyListeners();
    // Not connected yet: the start screen connects with these. A connect that
    // is already running notices the change itself (see _connectLatest).
    if (!_online) return;
    if (_loginPending) {
      _retries = 0; // new settings: don't wait out an earlier failure
      _retryTimer?.cancel();
      _catchUp();
    } else if (next.guideFingerprint != old.guideFingerprint) {
      unawaited(loadEpg());
    }
  }

  // ---- Changing logins while running ----

  /// True while [resetConnections] replaces the tunnel. The players are
  /// stopped and start again by themselves when it ends.
  bool resetting = false;

  /// Set by the UI: closes every open stream (they resume after the reset).
  Future<void> Function()? stopStreams;

  /// Set by the UI: whether a stream is open here, playing or paused.
  bool Function()? isStreaming;

  /// Goes up whenever the channels come from a different login, so anything
  /// still playing with the old one must be reopened.
  int loginRev = 0;

  /// Connected, and not disconnected by the user since.
  bool _online = false;
  bool get online => _online;
  int _disconnects = 0; // so a connect in progress notices a Disconnect

  /// The settings the running tunnel and the loaded channels were made with.
  /// They fall behind [settings] when a change arrives while busy.
  String _vpnApplied = '', _playlistApplied = '';
  Timer? _retryTimer;
  int _retries = 0;
  static const _maxRetries = 8;

  bool get _loginPending => settings.vpnFingerprint != _vpnApplied || settings.playlistFingerprint != _playlistApplied;

  /// Applies a login change that hasn't taken effect yet. Does nothing while
  /// busy: every busy operation calls this again when it ends.
  void _catchUp() {
    if (!_online || busy || (_retryTimer?.isActive ?? false)) return;
    if (vpnUp && !_loginPending) return;
    // After a failed attempt that did get a fresh tunnel, only the channel
    // list is missing.
    if (_retries > 0 && vpnUp && settings.vpnFingerprint == _vpnApplied) {
      unawaited(reloadPlaylist());
    } else if (_loginPending || _retries > 0) {
      unawaited(resetConnections());
    }
  }

  /// Schedules another attempt after a failure (5 s, 10 s, … 60 s).
  void _afterAttempt(bool ok) {
    _retryTimer?.cancel();
    if (ok) {
      _retries = 0;
      _catchUp(); // something may have changed meanwhile
    } else if (_online && _retries < _maxRetries) {
      _retryTimer = Timer(Duration(seconds: min(5 << _retries++, 60)), () {
        _retryTimer = null;
        _catchUp();
      });
    }
  }

  /// Drops every stream and the VPN tunnel, connects a fresh one (another PIA
  /// server if the region has one) and reloads the channels with the current
  /// login. Runs by itself when the login changes; also a button. Nothing can
  /// play in between: the gateway refuses everything without a tunnel.
  Future<bool> resetConnections({bool reloadChannels = true}) async {
    if (busy || !settings.complete) return false;
    resetting = true;
    _retryTimer?.cancel();
    _online = true;
    _setBusy('Resetting the connection…');
    var ok = false;
    try {
      await stopStreams?.call();
      // Let the closed streams reach the provider through the old tunnel, or
      // it may go on counting them against the account's connection limit.
      await Future<void>.delayed(streamCloseDelay);
      await disconnectVpn();
      _apply(vpnStatus());
      ok = await _connectLatest(reloadChannels: reloadChannels);
    } catch (e) {
      error = '$e';
    } finally {
      resetting = false;
      _setBusy(null);
    }
    _afterAttempt(ok);
    return ok;
  }

  /// [c] as it is in the loaded playlist. Screens keep channel lists from when
  /// they were opened, whose URLs may contain a login that has been replaced.
  Channel currentChannel(Channel c) {
    final pl = playlist;
    if (pl == null || (c.index < pl.channels.length && identical(pl.channels[c.index], c))) return c;
    if (!identical(_byKeyFor, pl)) {
      _byKeyFor = pl;
      _byKey = {};
      for (final x in pl.channels) {
        (_byKey[x.favKey] ??= []).add(x);
      }
    }
    final same = _byKey[c.favKey];
    if (same == null) return c;
    // Several channels can share a name: prefer the same stream id.
    String id(Channel x) => Uri.tryParse(x.url)?.pathSegments.lastOrNull ?? '';
    return same.length == 1 ? same.first : same.firstWhere((x) => id(x) == id(c), orElse: () => same.first);
  }

  Playlist? _byKeyFor;
  Map<String, List<Channel>> _byKey = const {};

  // Replaced in tests.
  @visibleForTesting
  Future<VpnStatus> Function({required String username, required String password, required String region}) connectVpn = VpnCore.connect;
  @visibleForTesting
  Future<void> Function() disconnectVpn = VpnCore.disconnect;
  @visibleForTesting
  VpnStatus Function() vpnStatus = VpnCore.status;
  @visibleForTesting
  late Future<Playlist> Function(Settings) downloadPlaylist = _loadPlaylist;
  @visibleForTesting
  Duration streamCloseDelay = const Duration(milliseconds: 500);

  void _setBusy(String? text) {
    busy = text != null;
    busyText = text;
    notifyListeners();
  }

  /// Connects the VPN, then downloads the channel list through it.
  Future<bool> connectAndLoad(Settings s) async {
    if (s.syncState.isEmpty) s.syncState = settings.syncState; // keep sync key/pairing
    settings = s;
    await SettingsStore.save(s);
    _setBusy('Connecting to PIA…');
    var ok = false;
    try {
      ok = await _connectLatest();
    } finally {
      _setBusy(null);
    }
    if (ok) _afterAttempt(true);
    return ok;
  }

  /// Connects and loads the channels with [settings]. If those are replaced
  /// meanwhile (a phone/TV starts with its saved login while the PC is sending
  /// a new one), starts over with the new ones instead of ending up on the old.
  Future<bool> _connectLatest({bool reloadChannels = true}) async {
    final disconnects = _disconnects;
    for (;;) {
      final s = settings;
      final vf = s.vpnFingerprint, pf = s.playlistFingerprint;
      error = null;
      final ok = await _connectOnce(s, vf, pf, reloadChannels: reloadChannels);
      if (disconnects != _disconnects) {
        // Disconnect was pressed meanwhile: it wins.
        _online = false;
        await disconnectVpn();
        _apply(vpnStatus());
        return false;
      }
      if (settings.vpnFingerprint == vf && settings.playlistFingerprint == pf) return ok;
      reloadChannels = true;
    }
  }

  Future<bool> _connectOnce(Settings s, String vf, String pf, {required bool reloadChannels}) async {
    try {
      final st = await connectVpn(username: s.username, password: s.password, region: s.region);
      _apply(st);
      _startPolling(); // also after a failure: the status must stay current
      if (!st.healthy) {
        error = st.error ?? 'VPN connection failed';
        return false;
      }
      _vpnApplied = vf;
      if (reloadChannels) {
        _setBusy('Loading channels through VPN…');
        final pl = await downloadPlaylist(s);
        if (pl.channels.isEmpty) {
          error = 'The playlist contained no channels.';
          return false;
        }
        _setPlaylist(pl, pf);
        await _carryOver();
      }
      _online = true;
      unawaited(loadEpg());
      return true;
    } catch (e) {
      error = '$e';
      return false;
    }
  }

  void _setPlaylist(Playlist pl, String fingerprint) {
    playlist = pl;
    if (fingerprint == _playlistApplied) return;
    _playlistApplied = fingerprint;
    loginRev++;
  }

  Future<void> reloadPlaylist() async {
    if (!vpnUp || busy) return;
    _setBusy('Reloading channels through VPN…');
    final s = settings;
    final pf = s.playlistFingerprint;
    var ok = false;
    try {
      final pl = await downloadPlaylist(s);
      if (pl.channels.isEmpty) throw StateError('The playlist contained no channels.');
      _setPlaylist(pl, pf);
      await _carryOver();
      error = null;
      ok = true;
    } catch (e) {
      error = '$e';
    } finally {
      _setBusy(null);
    }
    // A failed plain refresh changes nothing; a pending login change is retried.
    _afterAttempt(ok || !_loginPending);
    unawaited(loadEpg());
  }

  /// Switches to a different playlist or login. The new list is downloaded
  /// (through the VPN) before anything is replaced, so a bad URL leaves the
  /// current channels in place. Then all connections are reset, so nothing
  /// keeps using the old login. Returns an error message or null.
  Future<String?> changePlaylist(PlaylistSourceValue v) async {
    if (!vpnUp) return 'VPN is not connected';
    if (busy) return 'Still busy; try again in a moment.';
    final probe = Settings()..apply(v);
    final url = probe.effectivePlaylistUrl;
    if (url.isEmpty) return 'Playlist details are incomplete';
    var changed = false;
    _setBusy('Loading new playlist through VPN…');
    try {
      final pl = await downloadPlaylist(probe);
      if (pl.channels.isEmpty) return 'That playlist contained no channels.';
      settings.apply(v);
      changed = settings.playlistFingerprint != _playlistApplied;
      _setPlaylist(pl, settings.playlistFingerprint);
      _carryOverAll(pl.channels);
      await SettingsStore.save(settings);
    } catch (e) {
      return '$e';
    } finally {
      _setBusy(null);
    }
    if (changed) {
      if (!await resetConnections(reloadChannels: false)) {
        return 'The new login is saved, but the VPN could not reconnect: ${error ?? 'unknown error'}. Trying again by itself.';
      }
      return null;
    }
    unawaited(loadEpg());
    return null;
  }

  // ---- Favorites ----

  /// PC: re-match favorites, assigned channels and guide pins to the loaded
  /// playlist (see carryOverFavorites); the phone/TV gets the result from the PC.
  Future<void> _carryOver() async {
    final pl = playlist;
    if (pl == null || managedByPc) return;
    if (_carryOverAll(pl.channels)) {
      _profileRev++;
      notifyListeners();
      await SettingsStore.save(settings);
    }
  }

  bool _carryOverAll(List<Channel> channels) {
    var changed = false;
    for (final (i, p) in settings.profiles.indexed) {
      // Guide pins are shared by all profiles: carry them over once.
      if (carryOverFavorites(channels, p.favorites, i == 0 ? settings.guideMaps : {})) changed = true;
      if (p.restricted && carryOverFavorites(channels, p.allowedChannels, {})) changed = true;
    }
    return changed;
  }

  bool isFavorite(Channel c) => settings.favorites.contains(c.favKey);

  /// Stars or unstars a channel for the active profile. On a phone/TV the
  /// change shows at once and is sent to the PC, which owns the settings.
  Future<void> toggleFavorite(Channel c) async {
    final k = c.favKey;
    final add = !settings.favorites.remove(k);
    if (add) settings.favorites.add(k);
    notifyListeners();
    if (managedByPc) {
      settings.pendingFavOps.add(FavOp(id: Profile.newId(), profile: settings.activeProfile.id, key: k, add: add));
      await SettingsStore.saveQuietly(settings);
      phoneSync?.pushNow();
      return;
    }
    await SettingsStore.save(settings);
  }

  /// PC: favorite changes made on devices (see FavOp).
  Future<void> applyDeviceFavOps(List<FavOp> ops) async {
    if (managedByPc || !settings.applyFavOps(ops)) return;
    notifyListeners();
    await SettingsStore.save(settings);
    if (settings.guideFingerprint != _lastGuideFp) unawaited(loadEpg());
  }

  // ---- Profiles ----

  /// Settings, guide pins and profiles can be changed only on the PC, and
  /// only from an admin profile.
  bool get canManage => !managedByPc && !settings.activeProfile.restricted;

  /// Switches this device to another profile (PIN checks are the UI's job).
  Future<void> switchProfile(String id) async {
    if (settings.profileById(id) == null) return;
    settings.activeProfileId = id;
    _profileRev++;
    notifyListeners();
    await SettingsStore.saveQuietly(settings); // device-local, nothing to publish
  }

  /// Local stations: this device's cities and radius (device-local, any
  /// device may change them, nothing is published).
  Future<void> setLocalStations({List<String>? cities, int? radius}) async {
    if (cities != null) settings.localCities = List.of(cities);
    if (radius != null) settings.localRadius = radius;
    notifyListeners();
    await SettingsStore.saveQuietly(settings);
  }

  /// PC admin: replaces the profile list (add / edit / delete).
  Future<void> saveProfiles(List<Profile> profiles) async {
    if (!canManage || profiles.isEmpty || !profiles.any((p) => !p.restricted)) return;
    final before = settings.guideFingerprint;
    // The editor doesn't touch favorites; keep the live ones (a device may
    // have starred something while the editor was open).
    for (final p in profiles) {
      if (settings.profileById(p.id) case final cur?) p.favorites = cur.favorites;
    }
    settings.profiles = profiles;
    _profileRev++;
    notifyListeners();
    await SettingsStore.save(settings);
    if (settings.guideFingerprint != before) unawaited(loadEpg());
  }

  int _profileRev = 0;
  (Playlist?, Settings, int, Playlist?)? _visibleCache;

  /// The playlist as the active profile may see it: everything for admins,
  /// only the assigned channels and groups for restricted profiles. All
  /// channel lists, search, the guide and the player work from this.
  Playlist? get visiblePlaylist {
    final pl = playlist;
    final c = _visibleCache;
    if (c != null && identical(c.$1, pl) && identical(c.$2, settings) && c.$3 == _profileRev) return c.$4;
    final access = settings.activeProfile.access;
    final out = pl == null || access == null
        ? pl
        : Playlist([for (final ch in pl.channels) if (access.allows(ch)) ch], epgUrls: pl.epgUrls);
    _visibleCache = (pl, settings, _profileRev, out);
    return out;
  }

  /// Corrects a channel's guide by pinning it (or with null, back to
  /// automatic matching) to a channel in a guide source, then reloads the guide.
  Future<void> setGuideMapping(Channel c, GuideMapping? m) async {
    if (managedByPc) return;
    if (m == null) {
      settings.guideMaps.remove(c.favKey);
    } else {
      settings.guideMaps[c.favKey] = m;
    }
    notifyListeners();
    await SettingsStore.save(settings);
    await loadEpg();
  }

  /// Saves several pins at once (auto-find), then reloads the guide once.
  Future<void> setGuideMappings(Map<Channel, GuideMapping> ms) async {
    if (managedByPc) return;
    for (final e in ms.entries) {
      settings.guideMaps[e.key.favKey] = e.value;
    }
    notifyListeners();
    await SettingsStore.save(settings);
    await loadEpg();
  }

  /// Favorite channels from the current playlist, in the order they were added.
  /// Cached: screens ask for it on every build, and building it walks the
  /// whole playlist.
  List<Channel> get favoriteChannels {
    final pl = visiblePlaylist;
    final favs = settings.favorites;
    if (pl == null || favs.isEmpty) return const [];
    final key = (pl, favs, Object.hashAll(favs));
    final c = _favCache;
    if (c != null && c.$1 == key) return c.$2;
    final want = favs.toSet();
    final byKey = <String, Channel>{};
    for (final c in pl.channels) {
      if (want.contains(c.favKey)) byKey.putIfAbsent(c.favKey, () => c);
    }
    final out = List<Channel>.unmodifiable([
      for (final k in favs)
        if (byKey[k] case final c?) c,
    ]);
    _favCache = (key, out);
    return out;
  }

  ((Playlist, List<String>, int), List<Channel>)? _favCache;

  /// PC admin: the channels restricted profiles can see, in playlist order.
  /// With [profileId], only that profile's; otherwise every restricted
  /// profile's combined. Lets the admin find (and fix the guide of) the
  /// channels other viewers watch. Empty unless [canManage].
  List<Channel> restrictedProfileChannels({String? profileId}) {
    final pl = playlist;
    if (pl == null || !canManage) return const [];
    final c = _restrictedCache;
    if (c == null || !identical(c.$1, pl) || !identical(c.$2, settings) || c.$3 != _profileRev) {
      _restrictedCache = (pl, settings, _profileRev, {});
    }
    return _restrictedCache!.$4.putIfAbsent(profileId, () => _computeRestricted(pl, profileId));
  }

  (Playlist, Settings, int, Map<String?, List<Channel>>)? _restrictedCache;

  List<Channel> _computeRestricted(Playlist pl, String? profileId) {
    final access = [
      for (final p in settings.profiles)
        if (p.restricted && (profileId == null || p.id == profileId)) p.access!,
    ];
    if (access.isEmpty) return const [];
    return [
      for (final c in pl.channels)
        if (access.any((a) => a.allows(c))) c,
    ];
  }

  /// Guide sources in effect: playlist header URLs (if enabled) + user URLs.
  List<String> get epgUrls {
    final out = <String>[];
    void add(String u) {
      if (Gateway.isRoutable(u) && !out.contains(u)) out.add(u);
    }

    if (settings.usePlaylistEpg) {
      playlist?.epgUrls.forEach(add);
      settings.providerEpgUrls.forEach(add);
    }
    splitUrls(settings.epgUrl).forEach(add);
    return out;
  }

  /// Phone/TV: guide received from the PC.
  void setRemoteEpg(Epg e) {
    epg = e;
    epgError = null;
    epgLoading = false;
    notifyListeners();
  }

  /// Downloads all guide sources through the VPN (non-blocking for the UI).
  Future<void> loadEpg() async {
    _epgRefresh?.cancel();
    // Phone/TV: the PC sends its finished guide (see PhoneSyncClient); only
    // download guides here when the PC can't be reached.
    if (phoneSync != null && !phoneSync!.pcUnreachable) {
      notifyListeners();
      return;
    }
    final pl = playlist;
    final urls = [...epgUrls];
    // Guide channels the user picked by hand (any channel, see guideMaps).
    // Sources used only for those pins are fetched "map only": the Go core
    // scans them just for the pinned channels and never auto-matches them,
    // which is what lets a huge search-only guide back a few corrections.
    final maps = <({String key, String url, String id})>[];
    final mapOnly = <String>[];
    _lastGuideFp = settings.guideFingerprint;
    final mapped = <String>{};
    for (final c in pl?.channels ?? const <Channel>[]) {
      final m = settings.guideMaps[c.favKey];
      if (m == null || !Gateway.isRoutable(m.url) || !mapped.add(c.epgKey)) continue;
      maps.add((key: c.epgKey, url: m.url, id: m.id));
      if (!urls.contains(m.url)) {
        urls.add(m.url);
        mapOnly.add(m.url);
      }
    }
    if (pl == null || urls.isEmpty) {
      epg = null;
      epgError = pl == null ? null : 'No guide source configured';
      notifyListeners();
      return;
    }
    if (epgLoading) {
      _epgReloadPending = true; // settings changed mid-load: run again after
      return;
    }
    if (!vpnUp) {
      epgError = 'VPN is down; guide download blocked';
      notifyListeners();
      return;
    }
    epgLoading = true;
    epgError = null;
    notifyListeners();
    try {
      final req = Epg.buildRequest(urls, pl.channels, maps: maps, mapOnly: mapOnly);
      final e = await VpnCore.loadEpg(req);
      epg = e;
      final failed = e.sources.where((s) => !s.ok).toList();
      if (failed.isNotEmpty) epgError = failed.map((s) => redactUrl('${s.url}: ${s.error}')).join('\n');
    } catch (e) {
      epgError = '$e';
    } finally {
      epgLoading = false;
      // Guides cover ~36h; refresh well before they run out.
      _epgRefresh = Timer(const Duration(hours: 6), loadEpg);
      notifyListeners();
    }
    if (_epgReloadPending) {
      _epgReloadPending = false;
      unawaited(loadEpg());
    }
  }

  bool _epgReloadPending = false;
  String _lastGuideFp = '';

  Future<void> updateGuideSettings({required String epgUrl, required bool usePlaylistEpg, required bool showLogos}) async {
    settings
      ..epgUrl = epgUrl
      ..usePlaylistEpg = usePlaylistEpg
      ..showLogos = showLogos;
    await SettingsStore.save(settings);
    notifyListeners();
    await loadEpg();
  }

  /// Downloads the channel list for [s] through the VPN.
  /// Provider login uses the Xtream player_api.php (what TiviMate/Smarters
  /// use), falling back to the get.php M3U only if the API does not exist.
  Future<Playlist> _loadPlaylist(Settings s) async {
    // From the live settings: [s] may be only a new login being tried.
    final keep = {for (final p in settings.profiles) ...[...p.favorites, ...p.allowedChannels]};
    final gw = gateway;
    if (gw == null || !vpnUp) throw StateError('VPN is not connected');
    final login = s.source == PlaylistSource.login;
    final x = login ? Xtream(Settings.normalizeServer(s.iptvServer), s.iptvUser, s.iptvPass) : Xtream.fromM3uUrl(s.playlistUrl);
    if (x != null) {
      String? ext;
      try {
        ext = Xtream.checkAuth(utf8.decode(await fetchViaVpn(gw.fetch(x.authUrl)), allowMalformed: true));
      } on ProviderHttpException catch (e) {
        if (e.status != 404) rethrow; // no API on this server: try the M3U below
      } on XtreamNotApi {
        if (login) rethrow; // an M3U link that only looked like Xtream: load it as M3U
      }
      if (ext != null) {
        _setBusy('Loading channels through VPN…');
        final cats = await fetchViaVpn(gw.fetch(x.categoriesUrl)).then((b) => utf8.decode(b, allowMalformed: true)).catchError((_) => '[]');
        final streams = await fetchViaVpn(gw.fetch(x.streamsUrl), timeout: const Duration(seconds: 90));
        final format = ext;
        return Isolate.run(() => ChannelGroups.filter(x.buildPlaylist(cats, utf8.decode(streams, allowMalformed: true), format), keep));
      }
    }
    final bytes = await fetchViaVpn(gw.fetch(s.effectivePlaylistUrl), timeout: const Duration(seconds: 60));
    return Isolate.run(() => ChannelGroups.filter(parseM3u(utf8.decode(bytes, allowMalformed: true)), keep));
  }

  /// Asks the provider whether it also has movies and series (not for
  /// restricted profiles). Nothing is saved and the channel list doesn't change.
  Future<OnDemandReport> checkOnDemand() async {
    if (settings.activeProfile.restricted) throw StateError('Only an admin profile can check this');
    final gw = gateway;
    if (gw == null || !vpnUp) throw StateError('VPN is not connected');
    final s = settings;
    final login = s.source == PlaylistSource.login;
    final x = Xtream.of(s);
    if (x != null) {
      try {
        return await checkOnDemandApi(x, (url, timeout) => fetchViaVpn(gw.fetch(url), timeout: timeout));
      } on ProviderHttpException catch (e) {
        if (e.status != 404) rethrow; // no API: count the loaded M3U below
      } on XtreamNotApi {
        if (login) rethrow;
      }
    }
    final pl = playlist;
    if (pl == null) throw StateError('No playlist is loaded');
    return countOnDemandInPlaylist(pl);
  }

  /// PC: the key for looking up movie genres; empty turns that off.
  Future<void> setTmdbKey(String key) async {
    if (!canManage) return;
    settings.tmdbKey = key.trim();
    await SettingsStore.saveQuietly(settings); // devices don't get it
    notifyListeners(); // starts the lookup (VodLibrary)
  }

  /// Fetches a gateway URL. Never touches the network directly: the client is
  /// pinned to loopback with proxies disabled.
  static Future<Uint8List> fetchViaVpn(String gatewayUrl, {Duration timeout = const Duration(seconds: 30)}) async {
    final uri = Uri.parse(gatewayUrl);
    if (uri.host != '127.0.0.1') throw StateError('refusing non-gateway URL');
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      // Providers (often behind Cloudflare) block the default "Dart/x" agent.
      ..userAgent = kPlayerUserAgent
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      final resp = await req.close().timeout(timeout);
      // The gateway's own 503 means the tunnel is down. It sends text/plain;
      // a provider 503 is passed through as-is.
      if (resp.statusCode == 503 && resp.headers.value('x-iptv-gateway') == 'down') {
        throw StateError('VPN is down — request blocked');
      }
      if (resp.statusCode != 200) {
        await resp.drain<void>().catchError((_) {});
        throw ProviderHttpException(resp.statusCode);
      }
      final b = BytesBuilder(copy: false);
      await resp.forEach(b.add).timeout(timeout);
      return b.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  Future<void> disconnect() async {
    _online = false;
    _disconnects++;
    _retryTimer?.cancel();
    _retries = 0;
    _epgRefresh?.cancel();
    _poll?.cancel();
    _poll = null;
    await disconnectVpn();
    _apply(vpnStatus());
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _apply(vpnStatus()));
  }

  void _apply(VpnStatus st) {
    final changed = !st.sameAs(vpn);
    vpn = st;
    if (st.gatewayPort > 0 && st.gatewayToken.isNotEmpty) {
      if (gateway?.port != st.gatewayPort || gateway?.token != st.gatewayToken) {
        gateway = Gateway(st.gatewayPort, st.gatewayToken);
      }
    }
    if (changed) notifyListeners();
  }
}
