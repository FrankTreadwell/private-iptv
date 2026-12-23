import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'app_controller.dart';
import 'epg.dart' show redactUrl;
import 'vod.dart';
import 'vpn_core.dart';
import 'xtream.dart';

/// The provider's movies and shows. Each list is downloaded (through the VPN)
/// when its section is first opened, kept in memory only, and dropped when the
/// IPTV login changes.
class VodLibrary extends ChangeNotifier {
  VodLibrary._() {
    _app.addListener(_onApp);
  }
  static final VodLibrary instance = VodLibrary._();

  final _app = AppController.instance;
  static const _maxAge = Duration(hours: 12);
  static const _maxDetails = 40;

  final _state = {for (final k in VodKind.values) k: _Section()};
  final _details = LinkedHashMap<(VodKind, String), VodDetails>();
  String _login = '';

  VodCatalog? catalog(VodKind k) => _state[k]!.catalog;
  bool loading(VodKind k) => _state[k]!.loading;
  String? error(VodKind k) => _state[k]!.error;

  /// Whether the active profile gets the Movies and TV Shows sections.
  /// Restricted profiles don't (yet): nothing assigns titles to them, so they
  /// would see everything. A plain M3U link has no on-demand lists.
  bool get available => !_app.settings.activeProfile.restricted && Xtream.of(_app.settings) != null;

  /// Which provider the ids belong to. The same id is a different title at
  /// another one, so screens left open must not play it there.
  String get provider => Xtream.of(_app.settings)?.base ?? '';

  void _onApp() {
    final login = _app.settings.playlistFingerprint;
    if (login == _login) return;
    _login = login;
    _details.clear();
    var had = false;
    for (final s in _state.values) {
      had = had || s.catalog != null || s.loading || s.error != null;
      s.reset();
    }
    if (had) notifyListeners();
  }

  /// Loads the list if it's missing or old. Safe to call often.
  Future<void> ensure(VodKind k) async {
    final s = _state[k]!;
    if (s.loading || s.error != null) return; // after a failure: the Try again button
    if (s.catalog != null && DateTime.now().difference(s.loadedAt!) < _maxAge) return;
    await reload(k);
  }

  Future<void> reload(VodKind k) async {
    _onApp();
    final s = _state[k]!;
    if (s.loading || !available || !_app.vpnUp || _app.resetting) return;
    final x = Xtream.of(_app.settings)!;
    final gen = s.gen;
    s
      ..loading = true
      ..error = null;
    notifyListeners();
    VodCatalog? got;
    String? error;
    try {
      got = await downloadCatalog(k, x);
    } catch (e) {
      error = redactUrl('$e');
    }
    if (gen != s.gen) return; // the login changed meanwhile
    s.loading = false;
    if (got != null) {
      s
        ..catalog = got
        ..loadedAt = DateTime.now();
    } else {
      s.error = error;
    }
    notifyListeners();
  }

  /// Plot, cast, and for shows the episodes.
  Future<VodDetails> details(VodItem item) async {
    _onApp();
    final key = (item.kind, item.id);
    final had = _details.remove(key);
    if (had != null) return _details[key] = had; // most recently used last
    final x = Xtream.of(_app.settings);
    final gw = _app.gateway;
    if (x == null || gw == null || !_app.vpnUp) throw const VodException('VPN is not connected');
    final login = _login;
    final movie = item.kind == VodKind.movie;
    final body = await fetchText(gw.fetch(movie ? x.vodInfoUrl(item.id) : x.seriesInfoUrl(item.id)));
    final d = movie ? VodDetails.movie(body) : VodDetails.series(body);
    if (login == _login) {
      _details[key] = d;
      if (_details.length > _maxDetails) _details.remove(_details.keys.first);
    }
    return d;
  }

  /// Starts over, for tests.
  @visibleForTesting
  void clear() {
    _details.clear();
    for (final s in _state.values) {
      s.reset();
    }
  }

  // Replaced in tests.
  @visibleForTesting
  Future<VodCatalog> Function(VodKind, Xtream) downloadCatalog = _download;
  @visibleForTesting
  Future<String> Function(String gatewayUrl) fetchText = _fetchText;

  static Future<VodCatalog> _download(VodKind k, Xtream x) => VpnCore.vodCatalog(
      k,
      jsonEncode({
        'categories_url': k == VodKind.movie ? x.vodCategoriesUrl : x.seriesCategoriesUrl,
        'items_url': k == VodKind.movie ? x.vodStreamsUrl : x.seriesUrl,
        'id_key': k == VodKind.movie ? 'stream_id' : 'series_id',
      }));

  static Future<String> _fetchText(String url) async => utf8.decode(await AppController.fetchViaVpn(url), allowMalformed: true);
}

class _Section {
  VodCatalog? catalog;
  DateTime? loadedAt;
  bool loading = false;
  String? error;
  int gen = 0; // so an answer for an earlier login is dropped

  void reset() {
    catalog = null;
    loadedAt = null;
    loading = false;
    error = null;
    gen++;
  }
}
