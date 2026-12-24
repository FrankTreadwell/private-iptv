import 'dart:convert';
import 'dart:io';

import 'vod.dart';
import 'vod_versions.dart';

/// Which list a saved file holds. One made for other settings isn't used.
class VodListId {
  const VodListId(this.kind, this.provider, {required this.allLanguages});
  final VodKind kind;

  /// The provider's address without any login in it; the titles' ids are its.
  final String provider;
  final bool allLanguages;
}

/// The movie and show lists on disk, so that they show right away after the
/// app starts. Saved as they come out of [VodVersions.merge]: filtered, sorted
/// into genres and joined, without what TMDB said (that has its own file).
/// Slow: run these in an isolate.
abstract final class VodStore {
  /// Raise this whenever the fields below change, or the rules in
  /// vod_languages, vod_genres or vod_versions: older files are then ignored
  /// instead of showing the old result until the next download.
  static const format = 1;

  static Directory? directory = Platform.environment.containsKey('FLUTTER_TEST')
      ? null
      : Platform.isWindows
          ? Directory('${Platform.environment['APPDATA']}\\PrivateIPTV')
          : Directory.systemTemp.parent; // app's private data dir

  static String? pathOf(VodKind k) => directory == null ? null : '${directory!.path}${Platform.pathSeparator}vod_${k.name}.json.gz';

  static void write(String path, VodListId id, VodCatalog c, DateTime at) {
    final json = jsonEncode({
      'format': format,
      'kind': id.kind.name,
      'provider': id.provider,
      'all': id.allLanguages,
      'at': at.millisecondsSinceEpoch,
      'categories': c.categories,
      'listed': c.listed,
      'items': [for (final it in c.items) _item(it)],
    });
    final tmp = File('$path.${at.microsecondsSinceEpoch}.tmp');
    try {
      tmp.writeAsBytesSync(GZipCodec(level: 1).encode(utf8.encode(json)), flush: true);
      tmp.renameSync(path);
    } catch (_) {
      try {
        tmp.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  /// Null if there is no usable file for [id].
  static (VodCatalog, DateTime)? read(String path, VodListId id) {
    try {
      final f = File(path);
      if (!f.existsSync()) return null;
      final j = utf8.decoder.fuse(json.decoder).convert(gzip.decode(f.readAsBytesSync())) as Map<String, dynamic>;
      if (j['format'] != format || j['kind'] != id.kind.name || j['provider'] != id.provider || j['all'] != id.allLanguages) return null;
      return (
        VodCatalog(id.kind, (j['categories'] as List).cast<String>().toList(), [for (final e in j['items'] as List) _read(id.kind, e as List)],
            listed: (j['listed'] as List).cast<int>().toList()),
        DateTime.fromMillisecondsSinceEpoch(j['at'] as int),
      );
    } catch (_) {
      return null; // damaged: downloaded again
    }
  }

  static List<Object?> _item(VodItem it) => [
        it.id, it.name, it.title, it.searchKey, it.categories, it.poster, it.year, it.rating, it.added, it.ext, it.tmdb, it.genreText, it.genres, //
        it.released,
        if (it.quality case final q?) [q.uhd, q.dolbyVision, q.language, q.label] else null,
        [for (final v in it.versions) _item(v)],
      ];

  static VodItem _read(VodKind kind, List<Object?> e) => VodItem(
        kind: kind,
        id: e[0] as String,
        name: e[1] as String,
        title: e[2] as String,
        searchKey: e[3] as String,
        categories: (e[4] as List).cast<int>().toList(growable: false),
        poster: e[5] as String,
        year: e[6] as int,
        rating: (e[7] as num).toDouble(),
        added: e[8] as int,
        ext: e[9] as String,
        tmdb: e[10] as int,
        genreText: e[11] as String,
        genres: e[12] as int,
        released: e[13] as int,
        quality: switch (e[14]) {
          [final bool uhd, final bool dv, final String language, final String label] =>
            VodQuality(uhd: uhd, dolbyVision: dv, language: language, label: label),
          _ => null,
        },
        versions: [for (final v in e[15] as List) _read(kind, v as List)],
      );
}
