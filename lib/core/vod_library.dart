import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'app_controller.dart';
import 'epg.dart' show redactUrl;
import 'tmdb.dart';
import 'vod.dart';
import 'vod_genres.dart';
import 'vod_languages.dart';
import 'vod_store.dart';
import 'vpn_core.dart';
import 'xtream.dart';

/// The provider's movies and shows. When a section is first opened, its list
/// comes from the file saved last time (see VodStore), and is downloaded again
/// (through the VPN) in the background if that is old. Without a file, the
/// section waits for the download.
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

  /// The saved list is being read.
  bool reading(VodKind k) => _state[k]!.reading;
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

  /// The hidden titles aren't kept (a TV has little memory), so this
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

  VodListId _idOf(VodKind k, Xtream x) =>
      VodListId(k, (Uri.tryParse(x.base)?.replace(userInfo: '') ?? '').toString(), allLanguages: allLanguages);

  VodCatalog _withTmdb(VodCatalog base) => VodGenres.withTmdb(base, _tmdb.known, allLanguages: allLanguages);

  /// More is known from TMDB: sort again.
  void _onTmdb() {
    if (_tmdb.revision == _tmdbRev) return;
    _tmdbRev = _tmdb.revision;
    for (final s in _state.values) {
      if (s.base != null) s.catalog = _withTmdb(s.base!);
    }
    notifyListeners();
  }

  void _onApp() {
    _tmdb.resume();
    final login = _app.settings.playlistFingerprint;
    if (login == _login) return;
    // The saved list may be another account's: show it, but get this one's.
    if (_login.isNotEmpty) _savedAreOld = true;
    _login = login;
    _details.clear();
    var had = false;
    for (final s in _state.values) {
      had = had || s.catalog != null || s.loading || s.error != null;
      s.reset();
    }
    if (had) notifyListeners();
  }

  bool _savedAreOld = false;

  /// Loads the list if it's missing or old. Safe to call often. The saved one
  /// shows even without the VPN.
  Future<void> ensure(VodKind k) async {
    _onApp();
    final s = _state[k]!;
    if (s.reading) return;
    if (s.catalog == null && !s.triedSaved && available) await _readSaved(k, s);
    if (s.reading || s.loading || s.error != null || _app.busy) return; // after a failure: the Try again button
    final now = DateTime.now();
    if (s.catalog != null && (now.difference(s.loadedAt!) < _maxAge || s.retryAt != null && now.isBefore(s.retryAt!))) return;
    await reload(k);
  }

  Future<void> _readSaved(VodKind k, _Section s) async {
    s
      ..triedSaved = true
      ..reading = true;
    final gen = s.gen;
    notifyListeners();
    final got = await readSaved(_idOf(k, Xtream.of(_app.settings)!));
    if (!_tmdb.loaded) await _tmdb.load(); // or everything would move a moment later
    if (gen != s.gen) return;
    s.reading = false;
    if (got != null && s.catalog == null) {
      s
        ..base = got.$1
        ..catalog = _withTmdb(got.$1)
        ..loadedAt = _savedAreOld ? DateTime.fromMillisecondsSinceEpoch(0) : got.$2;
    }
    notifyListeners();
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
      s.retryAt = null;
    } else if (s.catalog != null) {
      s.retryAt = DateTime.now().add(const Duration(minutes: 30)); // keep showing the one there is
    } else {
      s.error = error;
    }
    notifyListeners();
    if (got != null) await _want(k, got);
  }

  /// Has TMDB asked about the titles in [got] that are new or due.
  Future<void> _want(VodKind k, VodCatalog got) async {
    await _tmdb.load(); // or known ones would be asked again
    final cats = got.categories;
    bool shown(VodItem it) => it.genres != 0 || it.categories.any((c) => VodLanguages.isItalian(cats[c]));
    // Newest first: that is what people look at.
    final sorted = [for (final it in got.items) if (it.tmdb > 0 && shown(it)) it]..sort((a, b) => b.added.compareTo(a.added));
    _tmdb.want(sorted.map((it) => k == VodKind.movie ? it.tmdb : -it.tmdb));
  }

  /// PC, at night (see DailyCheck): downloads the list to find new titles,
  /// whichever profile is active. It is only kept, in place of the old one,
  /// if the section has been opened. False if that failed.
  Future<bool> checkForNew(VodKind k) async {
    _onApp();
    final s = _state[k]!;
    final x = Xtream.of(_app.settings);
    if (x == null || s.loading || !_app.vpnUp || _app.resetting) return false;
    final gen = s.gen;
    try {
      final got = await downloadCatalog(k, x);
      if (gen != s.gen) return false; // the login or the languages changed meanwhile
      if (s.catalog != null) {
        s
          ..base = got
          ..catalog = _withTmdb(got)
          ..loadedAt = DateTime.now();
        notifyListeners();
      }
      s.triedSaved = false; // there is a file now
      await _want(k, got);
      return true;
    } catch (_) {
      return false; // tried again later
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
    _savedAreOld = false;
    for (final s in _state.values) {
      s.reset();
    }
  }

  // Replaced in tests.
  @visibleForTesting
  Future<VodCatalog> Function(VodKind, Xtream) downloadCatalog = _download;
  @visibleForTesting
  Future<(VodCatalog, DateTime)?> Function(VodListId) readSaved = _readFile;
  @visibleForTesting
  void Function(bool all) saveLanguages = (all) => _languagesFile.writeAsStringSync(all ? 'all' : 'filtered');
  @visibleForTesting
  Future<String> Function(String gatewayUrl) fetchText = _fetchText;

  static Future<(VodCatalog, DateTime)?> _readFile(VodListId id) async {
    final path = VodStore.pathOf(id.kind);
    return path == null ? null : Isolate.run(() => VodStore.read(path, id));
  }

  static Future<VodCatalog> _download(VodKind k, Xtream x) => VpnCore.vodCatalog(
      instance._idOf(k, x),
      jsonEncode({
        'categories_url': k == VodKind.movie ? x.vodCategoriesUrl : x.seriesCategoriesUrl,
        'items_url': k == VodKind.movie ? x.vodStreamsUrl : x.seriesUrl,
        'id_key': k == VodKind.movie ? 'stream_id' : 'series_id',
      }),
      savePath: VodStore.pathOf(k));

  static Future<String> _fetchText(String url) async => utf8.decode(await AppController.fetchViaVpn(url), allowMalformed: true);
}

class _Section {
  VodCatalog? base; // before TMDB's genres
  VodCatalog? catalog;
  DateTime? loadedAt;
  bool loading = false;
  bool reading = false, triedSaved = false; // the file
  DateTime? retryAt; // after a failed update of a list that is there
  String? error;
  int gen = 0; // so an answer for an earlier login is dropped

  void reset() {
    base = catalog = null;
    loadedAt = retryAt = null;
    loading = reading = triedSaved = false;
    error = null;
    gen++;
  }
}
