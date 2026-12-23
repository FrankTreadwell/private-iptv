import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_controller.dart';
import 'epg.dart' show redactUrl;
import 'tmdb.dart';
import 'vod.dart';
import 'vod_genres.dart';
import 'vpn_core.dart';
import 'xtream.dart';

/// The provider's movies and shows. Each list is downloaded (through the VPN)
/// when its section is first opened, kept in memory only, and dropped when the
/// IPTV login changes.
class VodLibrary extends ChangeNotifier {
  VodLibrary._() {
    _app.addListener(_onApp);
    _tmdb.addListener(_onTmdb);
    unawaited(_tmdb.load());
  }
  static final VodLibrary instance = VodLibrary._();

  final _app = AppController.instance;
  final _tmdb = TmdbGenres.instance;
  int _tmdbRev = 0;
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

  /// Show every language instead of English, Italian and anime (see
  /// VodLanguages). Kept per device; off at first.
  bool get allLanguages => _allLanguages ??= _readAllLanguages();
  bool? _allLanguages;

  static File get _languagesFile => Platform.isWindows
      ? File('${Platform.environment['APPDATA']}\\PrivateIPTV\\vod_languages.txt')
      : File('${Directory.systemTemp.parent.path}/vod_languages.txt'); // app's private data dir

  static bool _readAllLanguages() {
    try {
      return _languagesFile.readAsStringSync().trim() == 'all';
    } catch (_) {
      return false; // never changed
    }
  }

  /// The hidden titles aren't kept in memory (a TV has little), so this
  /// downloads the lists again: [k] now, the other when it's opened.
  Future<void> setAllLanguages(bool on, VodKind k) async {
    _allLanguages = on;
    try {
      saveLanguages(on);
    } catch (_) {}
    for (final s in _state.values) {
      s.reset();
    }
    notifyListeners();
    await reload(k);
  }

  /// Which provider the ids belong to. The same id is a different title at
  /// another one, so screens left open must not play it there.
  String get provider => Xtream.of(_app.settings)?.base ?? '';

  VodCatalog _withTmdb(VodCatalog base) => VodGenres.withTmdb(base, _tmdb.known, allLanguages: allLanguages);

  /// More movie genres are known: sort the movies again.
  void _onTmdb() {
    if (_tmdb.revision == _tmdbRev) return;
    _tmdbRev = _tmdb.revision;
    final s = _state[VodKind.movie]!;
    if (s.base == null) return;
    s.catalog = _withTmdb(s.base!);
    notifyListeners();
  }

  void _onApp() {
    _tmdb.resume();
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
    if (gen != s.gen) return; // the login or the languages changed meanwhile
    s.loading = false;
    if (got != null) {
      s
        ..base = got
        ..catalog = _withTmdb(got)
        ..loadedAt = DateTime.now();
    } else {
      s.error = error;
    }
    notifyListeners();
    if (got != null && k == VodKind.movie) {
      // Newest first: that is what people look at.
      await _tmdb.load(); // or known ones would be asked again
      final sorted = [for (final it in got.items) if (it.genres != 0 && it.tmdb > 0) it]..sort((a, b) => b.added.compareTo(a.added));
      _tmdb.want(sorted.map((it) => it.tmdb));
    }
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
    _allLanguages = false;
    for (final s in _state.values) {
      s.reset();
    }
  }

  // Replaced in tests.
  @visibleForTesting
  Future<VodCatalog> Function(VodKind, Xtream) downloadCatalog = _download;
  @visibleForTesting
  void Function(bool all) saveLanguages = (all) => _languagesFile.writeAsStringSync(all ? 'all' : 'filtered');
  @visibleForTesting
  Future<String> Function(String gatewayUrl) fetchText = _fetchText;

  static Future<VodCatalog> _download(VodKind k, Xtream x) => VpnCore.vodCatalog(
      k,
      jsonEncode({
        'categories_url': k == VodKind.movie ? x.vodCategoriesUrl : x.seriesCategoriesUrl,
        'items_url': k == VodKind.movie ? x.vodStreamsUrl : x.seriesUrl,
        'id_key': k == VodKind.movie ? 'stream_id' : 'series_id',
      }),
      allLanguages: instance.allLanguages);

  static Future<String> _fetchText(String url) async => utf8.decode(await AppController.fetchViaVpn(url), allowMalformed: true);
}

class _Section {
  VodCatalog? base; // before TMDB's genres
  VodCatalog? catalog;
  DateTime? loadedAt;
  bool loading = false;
  String? error;
  int gen = 0; // so an answer for an earlier login is dropped

  void reset() {
    base = catalog = null;
    loadedAt = null;
    loading = false;
    error = null;
    gen++;
  }
}
