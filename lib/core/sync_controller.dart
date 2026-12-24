import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'app_controller.dart';
import 'device.dart';
import 'settings_store.dart';
import 'tmdb.dart';
import 'vpn_core.dart';
import 'watch_history.dart';

/// A phone that asked the PC for settings.
class SyncDevice {
  SyncDevice(this.pub, this.name, this.status, this.code, this.lastSeen);
  final String pub, name, status, code;
  final DateTime lastSeen;

  bool get pending => status == 'pending';
  bool get approved => status == 'approved';

  static SyncDevice fromJson(Map<String, dynamic> j) => SyncDevice(
        j['pub'] as String,
        (j['name'] as String?)?.isNotEmpty == true ? j['name'] as String : 'Unnamed device',
        j['status'] as String? ?? 'pending',
        j['code'] as String? ?? '',
        DateTime.fromMillisecondsSinceEpoch(((j['lastSeen'] as num?) ?? 0).toInt() * 1000),
      );
}

/// A setup a device holds, offered for restoring the PC.
class RestoreOption {
  RestoreOption(this.payload, this.when);
  final Map<String, dynamic> payload;
  final String when;

  String get summary {
    final p = payload;
    String host(String? u) => Uri.tryParse(u ?? '')?.host ?? '';
    final src = p['source'] == 'login'
        ? 'Provider login (${host(Settings.normalizeServer(p['iptv_server'] as String? ?? ''))})'
        : 'Playlist (${host(p['playlist_url'] as String?)})';
    final profiles = Profile.decodeAll(p['profiles'], legacyFavorites: (p['favorites'] as List?)?.whereType<String>().toList());
    final fav = profiles.fold(0, (n, p) => n + p.favorites.length);
    final maps = (p['guide_maps'] as Map?)?.length ?? 0;
    return '$src · ${profiles.length > 1 ? '${profiles.length} profiles · ' : ''}$fav favorites'
        '${maps > 0 ? ' · $maps pinned guides' : ''}';
  }
}

/// PC side: serves the settings to approved phones on the LAN and
/// republishes them on every save.
class PcSyncServer extends ChangeNotifier {
  PcSyncServer(this.app);
  final AppController app;

  bool running = false;
  String? error;
  int port = 0;
  List<String> addrs = const [];
  List<SyncDevice> devices = const [];
  int _stateGen = -1;
  String _last = '';
  Timer? _timer;

  List<SyncDevice> get pending => devices.where((d) => d.pending).toList();

  /// Setups that devices still hold and that differ from this PC's (by
  /// device pub). Used to restore the PC if its own copy was lost.
  Map<String, List<RestoreOption>> restoreOptions = const {};

  List<RestoreOption> _optionsFrom(Object? raw) {
    final mine = jsonEncode(app.settings.toSyncPayload());
    final seen = <String>{mine};
    final out = <RestoreOption>[];
    void consider(Object? p, String when) {
      if (p is! Map<String, dynamic>) return;
      final hasPlaylist = (p['playlist_url'] as String? ?? '').isNotEmpty || (p['iptv_server'] as String? ?? '').isNotEmpty;
      if (!hasPlaylist || !seen.add(jsonEncode(p))) return;
      out.add(RestoreOption(p, when));
    }

    if (raw is! Map) return out;
    for (final k in ['first', 'last']) {
      try {
        final s = jsonDecode(raw[k] as String? ?? '') as Map<String, dynamic>;
        consider(s['current'], 'what it had when it connected');
        consider(s['backup'], 'before the PC last changed it');
      } catch (_) {}
    }
    return out;
  }

  void start() {
    final r = SyncCore.serverStart(app.settings.syncState);
    if (r['error'] != null) {
      error = 'Sync server could not start: ${r['error']}';
      notifyListeners();
      return;
    }
    publish(app.settings);
    SettingsStore.onSaved = publish;
    TmdbGenres.instance.publishTo(SyncCore.publishGenres);
    unawaited(TmdbGenres.instance.load());
    final watched = WatchHistory.instance;
    void offer() => SyncCore.publishWatched(watched.encode());
    watched.attach(offer, device: false);
    // Even if it's empty: devices then send what they have.
    unawaited(watched.load().then((_) => offer()));
    _apply(r);
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => refresh());
  }

  /// Sends the current settings to phones (they receive them within a second).
  void publish(Settings s) => SyncCore.serverPublish(jsonEncode(s.toSyncPayload()));

  void refresh() => _apply(SyncCore.serverStatus());

  void decide(SyncDevice d, String action) {
    _apply(SyncCore.serverDecide(d.pub, action));
  }

  /// Favorite changes devices made for their profile travel in their latest
  /// snapshot until the PC acknowledges them (Settings.appliedFavOps).
  /// What was watched there comes the same way.
  void _takeChanges(Map<String, dynamic> snaps) {
    final ops = <FavOp>[];
    for (final d in devices) {
      if (!d.approved) continue;
      try {
        final last = (snaps[d.pub] as Map?)?['last'] as String? ?? '';
        if (last.isEmpty) continue;
        final snap = jsonDecode(last) as Map;
        ops.addAll(FavOp.decodeAll(snap['fav_ops']));
        unawaited(WatchHistory.instance.mergeFromDevice(snap['watched']));
      } catch (_) {}
    }
    final fresh = ops.where((op) => !app.settings.appliedFavOps.contains(op.id)).toList();
    if (fresh.isNotEmpty) unawaited(app.applyDeviceFavOps(fresh));
  }

  void _apply(Map<String, dynamic> st) {
    if (st['error'] != null) return;
    running = st['running'] as bool? ?? false;
    port = (st['port'] as num?)?.toInt() ?? 0;
    addrs = [for (final a in (st['addrs'] as List? ?? const [])) '$a'];
    devices = [for (final d in (st['devices'] as List? ?? const [])) SyncDevice.fromJson(d as Map<String, dynamic>)];
    final snaps = st['snapshots'] as Map<String, dynamic>? ?? const {};
    _takeChanges(snaps);
    restoreOptions = {
      for (final d in devices)
        if (_optionsFrom(snaps[d.pub]) case final o when o.isNotEmpty) d.pub: o,
    };
    final gen = (st['stateGen'] as num?)?.toInt() ?? 0;
    if (gen != _stateGen && st['state'] != null) {
      // Server key / approvals changed: persist (encrypted) without republishing.
      _stateGen = gen;
      final state = jsonEncode(st['state']);
      if (state != app.settings.syncState) {
        app.settings.syncState = state;
        unawaited(SettingsStore.saveQuietly(app.settings));
      }
    }
    final sig = jsonEncode([
      running,
      port,
      addrs,
      devices.map((d) => [d.pub, d.status, d.name]).toList(),
      restoreOptions.map((k, v) => MapEntry(k, v.map((o) => o.summary).toList())),
    ]);
    if (sig != _last) {
      _last = sig;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// Phone side: finds the PC on the LAN, waits for approval, then keeps a
/// long-poll open and applies every change the PC makes.
class PhoneSyncClient extends ChangeNotifier {
  PhoneSyncClient(this.app);
  final AppController app;

  String status = 'Looking for your PC on this Wi-Fi…';
  String? code; // shown while waiting for approval on the PC
  String? pcName;
  bool waitingApproval = false;
  bool identityMismatch = false;
  DateTime? lastSync;
  bool _stopped = false;
  bool _running = false;

  // Persisted in Settings.syncState.
  String _priv = '', _serverPub = '', _addr = '', _payloadHash = '';
  int _version = -1;

  bool get paired => _serverPub.isNotEmpty;

  void start() {
    if (_running) return;
    _running = true;
    _loadState();
    WatchHistory.instance.attach(pushNow, device: true);
    unawaited(_loop());
  }

  void _loadState() {
    try {
      final j = jsonDecode(app.settings.syncState) as Map<String, dynamic>;
      _priv = j['priv'] as String? ?? '';
      _serverPub = j['serverPub'] as String? ?? '';
      _addr = j['addr'] as String? ?? '';
      _payloadHash = j['hash'] as String? ?? '';
      _version = (j['version'] as num?)?.toInt() ?? -1;
      pcName = j['pcName'] as String?;
    } catch (_) {}
    if (_priv.isEmpty) {
      final r = Random.secure();
      _priv = base64.encode(List<int>.generate(32, (_) => r.nextInt(256)));
      _saveState();
    }
  }

  void _saveState() {
    app.settings.syncState =
        jsonEncode({'priv': _priv, 'serverPub': _serverPub, 'addr': _addr, 'hash': _payloadHash, 'version': _version, 'pcName': pcName});
    unawaited(SettingsStore.saveQuietly(app.settings));
  }

  /// Forget the paired PC (e.g. after reinstalling the PC app).
  void resetPairing() {
    _serverPub = '';
    _addr = '';
    _version = -1;
    identityMismatch = false;
    _saveState();
    _set('Looking for your PC on this Wi-Fi…');
  }

  /// Sends this device's snapshot (with its unacknowledged favorite changes)
  /// right away, alongside the long-poll that may be waiting for minutes.
  void pushNow() {
    if (_addr.isEmpty || !paired) return;
    unawaited(SyncCore.pull({
      'addr': _addr,
      'priv': _priv,
      'pinnedPub': _serverPub,
      'known': _version,
      'wait': false,
      'snapshot': _snapshot(),
      'name': _deviceName,
    }).catchError((_) => <String, dynamic>{}));
  }

  String get _deviceName => Device.model.isNotEmpty ? Device.model : (Device.isTv ? 'Android TV' : 'Android phone');

  void _set(String s, {String? code, bool waiting = false}) {
    status = s;
    this.code = code;
    waitingApproval = waiting;
    notifyListeners();
  }

  Future<List<String>> _broadcasts() async {
    final out = <String>{};
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          final p = a.address.split('.');
          if (p.length == 4 && (p[0] == '10' || p[0] == '192' || p[0] == '172')) out.add('${p[0]}.${p[1]}.${p[2]}.255');
        }
      }
    } catch (_) {}
    return out.toList();
  }

  Future<bool> _discover() async {
    final r = await SyncCore.discover(await _broadcasts());
    final servers = [for (final s in (r['servers'] as List? ?? const [])) s as Map<String, dynamic>];
    final pick = servers.where((s) => _serverPub.isEmpty || s['pub'] == _serverPub).firstOrNull;
    if (pick == null) {
      if (servers.isNotEmpty && paired) {
        // A PC answers, but with a different identity than the one we paired
        // with (its app was reinstalled or lost its settings). Never sync with
        // it silently; offer to pair instead.
        identityMismatch = true;
        pcName = servers.first['name'] as String?;
      }
      return false;
    }
    _addr = pick['addr'] as String;
    pcName = pick['name'] as String?;
    _saveState();
    return true;
  }

  Future<void> _loop() async {
    await WatchHistory.instance.load(); // its changes go along with every pull
    var fails = 0;
    while (!_stopped) {
      if (_addr.isEmpty) {
        if (!await _discover()) {
          _set(identityMismatch
              ? 'Found "${pcName ?? 'a PC'}", but it is not the PC this device was paired with '
                  '(its app may have been reinstalled or lost its settings). This device keeps its own setup until you pair.'
              : paired
              ? 'Your PC is not reachable. Is the app open on the PC and this phone on the same Wi-Fi?'
              : 'Looking for your PC on this Wi-Fi… Open the app on your PC.');
          await Future<void>.delayed(Duration(seconds: min(3 + fails++ * 2, 15)));
          continue;
        }
      }
      final r = await SyncCore.pull({
        'addr': _addr,
        'priv': _priv,
        'pinnedPub': _serverPub,
        'known': _version,
        'wait': lastSync != null, // first pull after launch answers at once, then long-poll
        // This device's own setup (sealed for the paired PC only), so the PC
        // can restore it if its own copy is ever lost.
        'snapshot': _snapshot(),
        'name': _deviceName,
      });
      if (r['error'] != null) {
        fails++;
        if (fails >= 2) _addr = ''; // PC IP may have changed: rediscover
        if (fails >= 3 && !pcUnreachable) {
          // PC is off: fall back to downloading the guide on this device.
          pcUnreachable = true;
          if (app.epg == null) unawaited(app.loadEpg());
        }
        _set(lastSync != null || app.settings.complete
            ? 'PC not reachable; using the last settings it sent.'
            : 'Cannot reach your PC (${r['error']}).');
        await Future<void>.delayed(Duration(seconds: min(2 + fails * 2, 15)));
        continue;
      }
      fails = 0;
      switch (r['status']) {
        case 'pending':
          _set('Approve this device on your PC.', code: r['code'] as String?, waiting: true);
          await Future<void>.delayed(const Duration(seconds: 2));
        case 'denied':
          _set('Your PC refused this device. Remove it from the PC\'s sync list to ask again.');
          await Future<void>.delayed(const Duration(seconds: 10));
        case 'mismatch':
          identityMismatch = true;
          _addr = '';
          _set('A different PC answered than the one this phone is paired with.');
          await Future<void>.delayed(const Duration(seconds: 10));
        case 'ok':
          if (_serverPub.isEmpty) _serverPub = r['serverPub'] as String;
          _version = (r['version'] as num).toInt();
          lastSync = DateTime.now();
          final payload = r['payload'] as Map<String, dynamic>;
          final hash = jsonEncode(payload).hashCode.toString();
          pcUnreachable = false;
          // Also compare the login itself: the note of what was applied must
          // never keep a device on an old one.
          final stale = (Settings()..applySyncPayload(payload)).playlistFingerprint != app.settings.playlistFingerprint;
          if (hash != _payloadHash || stale) {
            try {
              await app.applyRemoteSettings(payload);
            } catch (_) {
              _version = -1; // not applied: ask for it again
              await Future<void>.delayed(const Duration(seconds: 5));
              continue;
            }
          }
          // Only now: if the app is killed earlier, it applies them next time.
          _payloadHash = hash;
          _saveState();
          _set('Synced with ${pcName ?? 'your PC'}.');
          final ev = (r['epgVersion'] as num?)?.toInt() ?? 0;
          if (ev != 0 && ev != _epgVer) unawaited(_fetchEpg(ev));
          final gv = (r['genresVersion'] as num?)?.toInt() ?? 0;
          if (gv != 0) unawaited(_fetchGenres(gv));
          final wv = (r['watchedVersion'] as num?)?.toInt() ?? 0;
          if (wv != 0 && wv != _watchedVer) unawaited(_fetchWatched(wv));
        default:
          await Future<void>.delayed(const Duration(seconds: 5));
      }
    }
  }

  String _snapshot() {
    final s = app.settings;
    Object? backup;
    try {
      if (s.backupPayload.isNotEmpty) backup = jsonDecode(s.backupPayload);
    } catch (_) {}
    final ops = [for (final op in s.pendingFavOps) op.toJson()];
    final watched = WatchHistory.instance.pending;
    if (!s.complete && backup == null && ops.isEmpty && watched == null) return '';
    return jsonEncode({
      'current': s.complete ? s.toSyncPayload() : null,
      'backup': backup,
      if (ops.isNotEmpty) 'fav_ops': ops,
      if (watched != null) 'watched': watched,
    });
  }

  // ---- Guide from the PC ----

  /// True after the PC failed to answer several times in a row; the device
  /// then loads guides itself (see AppController.loadEpg).
  bool pcUnreachable = false;
  int _epgVer = 0;
  bool _epgFetching = false;

  /// Downloads the PC's finished guide (small, compressed, over the LAN)
  /// instead of fetching and parsing XMLTV on this weaker device.
  Future<void> _fetchEpg(int version) async {
    if (_epgFetching) return;
    _epgFetching = true;
    try {
      final e = await SyncCore.pullEpg({'addr': _addr, 'priv': _priv, 'pinnedPub': _serverPub});
      if (e != null) {
        _epgVer = version;
        app.setRemoteEpg(e);
      }
    } catch (_) {
      // Retried on the next sync answer (at most ~25 s later).
    } finally {
      _epgFetching = false;
    }
  }

  int _watchedVer = 0;
  bool _watchedFetching = false;

  /// What was watched on all devices, as the PC put it together.
  Future<void> _fetchWatched(int version) async {
    if (_watchedFetching) return;
    _watchedFetching = true;
    try {
      final w = await SyncCore.pullWatched({'addr': _addr, 'priv': _priv, 'pinnedPub': _serverPub});
      if (w == null) return;
      await WatchHistory.instance.receive(w);
      _watchedVer = version;
    } catch (_) {
      // Retried on the next sync answer, like the guide.
    } finally {
      _watchedFetching = false;
    }
  }

  bool _genresFetching = false;

  /// What the PC looked up at TMDB: only the changes since this device's own
  /// copy, which survives restarts (see TmdbGenres).
  Future<void> _fetchGenres(int version) async {
    if (_genresFetching) return;
    _genresFetching = true;
    try {
      final tmdb = TmdbGenres.instance;
      await tmdb.load();
      if (tmdb.version == version) return;
      final g = await SyncCore.pullGenres({
        'addr': _addr,
        'priv': _priv,
        'pinnedPub': _serverPub,
        'base': tmdb.base,
        'since': tmdb.known.isEmpty ? 0 : tmdb.version,
      });
      if (g != null) await tmdb.receive(g);
    } catch (_) {
      // Retried on the next sync answer, like the guide.
    } finally {
      _genresFetching = false;
    }
  }

  @override
  void dispose() {
    _stopped = true;
    super.dispose();
  }
}
