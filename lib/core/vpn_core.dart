import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'epg.dart';
import 'vod.dart';
import 'vod_genres.dart';
import 'vod_store.dart';
import 'vod_versions.dart';

/// Bindings to the Go VPN core (piacore.dll / libpiacore.so).
///
/// Blocking calls (connect, regions, disconnect) run on a background isolate;
/// the Go runtime is process-wide, so state is shared across isolates.
/// [VpnCore.status] is cheap and is called synchronously from the UI isolate.

typedef _StrNoArgC = Pointer<Utf8> Function();
typedef _StrOneArgC = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _VoidC = Void Function();
typedef _VoidD = void Function();
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);

class _Native {
  _Native(DynamicLibrary l)
      : regions = l.lookupFunction<_StrNoArgC, _StrNoArgC>('PiaRegions'),
        connect = l.lookupFunction<_StrOneArgC, _StrOneArgC>('PiaConnect'),
        status = l.lookupFunction<_StrNoArgC, _StrNoArgC>('PiaStatus'),
        disconnect = l.lookupFunction<_VoidC, _VoidD>('PiaDisconnect'),
        loadEpg = l.lookupFunction<_StrOneArgC, _StrOneArgC>('PiaLoadEpg'),
        guideChannels = l.lookupFunction<_StrOneArgC, _StrOneArgC>('PiaGuideChannels'),
        vodCatalog = l.lookupFunction<_StrOneArgC, _StrOneArgC>('PiaVodCatalog'),
        syncServerStart = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncServerStart'),
        syncServerPublish = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncServerPublish'),
        syncServerStatus = l.lookupFunction<_StrNoArgC, _StrNoArgC>('SyncServerStatus'),
        syncServerDecide = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncServerDecide'),
        syncDiscover = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncDiscover'),
        syncPull = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncPull'),
        syncPullEpg = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncPullEpg'),
        syncPublishGenres = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncPublishGenres'),
        syncPullGenres = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncPullGenres'),
        syncPublishWatched = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncPublishWatched'),
        syncPullWatched = l.lookupFunction<_StrOneArgC, _StrOneArgC>('SyncPullWatched'),
        _free = l.lookupFunction<_FreeC, _FreeD>('PiaFree');

  final _StrNoArgC regions;
  final _StrOneArgC connect;
  final _StrNoArgC status;
  final _VoidD disconnect;
  final _StrOneArgC loadEpg;
  final _StrOneArgC guideChannels;
  final _StrOneArgC vodCatalog;
  final _StrOneArgC syncServerStart, syncServerPublish, syncServerDecide, syncDiscover, syncPull, syncPullEpg, syncPublishGenres, syncPullGenres;
  final _StrOneArgC syncPublishWatched, syncPullWatched;
  final _StrNoArgC syncServerStatus;
  final _FreeD _free;

  // Lazily created once per isolate.
  static final _Native instance = _Native(_open());

  static DynamicLibrary _open() {
    if (Platform.isWindows) return DynamicLibrary.open('piacore.dll');
    if (Platform.isAndroid) return DynamicLibrary.open('libpiacore.so');
    throw UnsupportedError('Only Windows and Android are supported');
  }

  String take(Pointer<Utf8> p) {
    try {
      return p.toDartString();
    } finally {
      _free(p);
    }
  }
}

class PiaRegion {
  const PiaRegion(this.id, this.name, this.country, this.geo);
  final String id, name, country;
  final bool geo;
}

class VpnStatus {
  const VpnStatus({
    required this.state,
    required this.healthy,
    this.error,
    this.region,
    this.regionName,
    this.server,
    this.peerIp,
    this.gatewayPort = 0,
    this.gatewayToken = '',
    this.handshakeAgeSec = 0,
    this.rxBytes = 0,
    this.txBytes = 0,
  });

  static const disconnected = VpnStatus(state: 'disconnected', healthy: false);

  final String state;
  final bool healthy;
  final String? error, region, regionName, server, peerIp;
  final int gatewayPort, handshakeAgeSec, rxBytes, txBytes;
  final String gatewayToken;

  factory VpnStatus.fromJson(Map<String, dynamic> j) => VpnStatus(
        state: j['state'] as String? ?? (j['error'] != null ? 'failed' : 'disconnected'),
        healthy: j['healthy'] as bool? ?? false,
        error: j['error'] as String?,
        region: j['region'] as String?,
        regionName: j['regionName'] as String?,
        server: j['server'] as String?,
        peerIp: j['peerIp'] as String?,
        gatewayPort: (j['gatewayPort'] as num?)?.toInt() ?? 0,
        gatewayToken: j['gatewayToken'] as String? ?? '',
        handshakeAgeSec: (j['handshakeAgeSec'] as num?)?.toInt() ?? 0,
        rxBytes: (j['rxBytes'] as num?)?.toInt() ?? 0,
        txBytes: (j['txBytes'] as num?)?.toInt() ?? 0,
      );

  bool sameAs(VpnStatus o) =>
      state == o.state &&
      healthy == o.healthy &&
      error == o.error &&
      region == o.region &&
      server == o.server &&
      gatewayPort == o.gatewayPort;
}

class VpnCore {
  static Future<List<PiaRegion>> regions() async {
    final raw = await Isolate.run(() {
      final n = _Native.instance;
      return n.take(n.regions());
    });
    final j = jsonDecode(raw) as Map<String, dynamic>;
    if (j['error'] != null) throw Exception(j['error']);
    return [
      for (final r in (j['regions'] as List).cast<Map<String, dynamic>>())
        PiaRegion(r['id'] as String, r['name'] as String, r['country'] as String? ?? '', r['geo'] as bool? ?? false),
    ];
  }

  static Future<VpnStatus> connect({required String username, required String password, required String region}) async {
    final cfg = jsonEncode({'username': username, 'password': password, 'region': region});
    final raw = await Isolate.run(() {
      final n = _Native.instance;
      final p = cfg.toNativeUtf8();
      try {
        return n.take(n.connect(p));
      } finally {
        malloc.free(p);
      }
    });
    return VpnStatus.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  static VpnStatus status() {
    final n = _Native.instance;
    return VpnStatus.fromJson(jsonDecode(n.take(n.status())) as Map<String, dynamic>);
  }

  /// Downloads + parses XMLTV through the tunnel, then decodes the result,
  /// all on a background isolate.
  static Future<Epg> loadEpg(String requestJson) => Isolate.run(() {
        final n = _Native.instance;
        final p = requestJson.toNativeUtf8();
        try {
          return Epg.fromJson(n.take(n.loadEpg(p)));
        } finally {
          malloc.free(p);
        }
      });

  /// Lists the channels a guide offers (downloaded through the tunnel; stops
  /// reading at the first programme, so large guides are cheap).
  static Future<List<GuideChannel>> guideChannels(String url) => Isolate.run(() {
        final n = _Native.instance;
        final p = url.toNativeUtf8();
        final String raw;
        try {
          raw = n.take(n.guideChannels(p));
        } finally {
          malloc.free(p);
        }
        final j = jsonDecode(raw) as Map<String, dynamic>;
        if (j['error'] != null) throw Exception(j['error']);
        return [
          for (final c in (j['channels'] as List).cast<Map<String, dynamic>>())
            GuideChannel(c['id'] as String, [for (final n in (c['names'] as List? ?? const [])) '$n']),
        ];
      });

  /// Downloads the movie or series list through the tunnel and decodes it, all
  /// on a background isolate, which also saves it to [savePath].
  static Future<VodCatalog> vodCatalog(VodListId id, String requestJson, {String? savePath}) => Isolate.run(() {
        final n = _Native.instance;
        final p = requestJson.toNativeUtf8();
        try {
          final c = VodVersions.merge(VodGenres.sort(VodCatalog.decode(id.kind, n.take(n.vodCatalog(p))), allLanguages: id.allLanguages));
          try {
            if (savePath != null) VodStore.write(savePath, id, c, DateTime.now());
          } catch (_) {
            // Disk full, say. The list itself is fine; the next start downloads it again.
          }
          return c;
        } finally {
          malloc.free(p);
        }
      });

  static Future<void> disconnect() => Isolate.run(() => _Native.instance.disconnect());
}

/// PC <-> phone settings sync (Go syncsvc). All results are JSON maps; an
/// "error" key means failure.
class SyncCore {
  static Map<String, dynamic> _call1(Pointer<Utf8> Function(Pointer<Utf8>) f, String arg) {
    final n = _Native.instance;
    final p = arg.toNativeUtf8();
    try {
      return jsonDecode(n.take(f(p))) as Map<String, dynamic>;
    } finally {
      malloc.free(p);
    }
  }

  static Map<String, dynamic> serverStart(String state) => _call1(_Native.instance.syncServerStart, state);
  static Map<String, dynamic> serverPublish(String payload) => _call1(_Native.instance.syncServerPublish, payload);
  static Map<String, dynamic> serverStatus() {
    final n = _Native.instance;
    return jsonDecode(n.take(n.syncServerStatus())) as Map<String, dynamic>;
  }

  static Map<String, dynamic> serverDecide(String pub, String action) =>
      _call1(_Native.instance.syncServerDecide, jsonEncode({'pub': pub, 'action': action}));

  /// Blocking calls run on a background isolate.
  static Future<Map<String, dynamic>> discover(List<String> broadcasts) =>
      Isolate.run(() => _call1(_Native.instance.syncDiscover, jsonEncode({'broadcasts': broadcasts})));

  static Future<Map<String, dynamic>> pull(Map<String, Object?> req) =>
      Isolate.run(() => _call1(_Native.instance.syncPull, jsonEncode(req)));

  /// PC: offers what TMDB said (see TmdbGenres) to devices.
  static Map<String, dynamic> publishGenres(String json) => _call1(_Native.instance.syncPublishGenres, json);

  /// What changed in it since 'since' in [req]. Null when the PC has none;
  /// throws on failure.
  static Future<String?> pullGenres(Map<String, Object?> req) => _pullText(req, (n) => n.syncPullGenres);

  /// PC: offers what was watched (see WatchHistory) to devices.
  static Map<String, dynamic> publishWatched(String json) => _call1(_Native.instance.syncPublishWatched, json);

  /// The PC's. Null when it has none (an older app); throws on failure.
  static Future<String?> pullWatched(Map<String, Object?> req) => _pullText(req, (n) => n.syncPullWatched);

  static Future<String?> _pullText(Map<String, Object?> req, Pointer<Utf8> Function(Pointer<Utf8>) Function(_Native) call) {
    final arg = jsonEncode(req);
    return Isolate.run(() {
      final n = _Native.instance;
      final p = arg.toNativeUtf8();
      try {
        final raw = n.take(call(n)(p));
        if (raw == '{"none":true}') return null;
        if (raw.startsWith('{"error"')) throw Exception('the PC did not answer');
        return raw;
      } finally {
        malloc.free(p);
      }
    });
  }

  /// Fetches and parses the PC's finished guide on a background isolate.
  /// Null when the PC has no guide yet; throws on failure.
  static Future<Epg?> pullEpg(Map<String, Object?> req) {
    final arg = jsonEncode(req);
    return Isolate.run(() {
      final n = _Native.instance;
      final p = arg.toNativeUtf8();
      final String raw;
      try {
        raw = n.take(n.syncPullEpg(p));
      } finally {
        malloc.free(p);
      }
      if (raw.length < 64 && raw.contains('"none"')) return null;
      return Epg.fromJson(raw); // throws on {"error":...}
    });
  }
}
