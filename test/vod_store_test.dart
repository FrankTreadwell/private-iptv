import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/vod_genres.dart';
import 'package:private_iptv/core/vod_store.dart';
import 'package:private_iptv/core/vod_versions.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('vod'));
  tearDown(() => dir.delete(recursive: true));

  const id = VodListId(VodKind.movie, 'http://p:80', allLanguages: false);
  final list = VodVersions.merge(
      VodGenres.sort(VodCatalog(VodKind.movie, [
        'EN - HORROR',
        'IT - WESTERN',
        '4K MOVIES'
      ], [
        VodItem(kind: VodKind.movie, id: '1', name: 'EN - Amélie (2001)', categories: const [0], added: 3, tmdb: 11, poster: 'http://x/a.jpg', rating: 7.5, ext: 'mkv'),
        VodItem(kind: VodKind.movie, id: '2', name: '4K-EN - Amélie (2001)', categories: const [0, 2], added: 9, tmdb: 11, released: 20010425, ext: 'mp4'),
        VodItem(kind: VodKind.movie, id: '3', name: 'IT - Django', categories: const [1], added: 2, genreText: 'x'),
      ])),
      dolbyVision: true);

  // Everything a title has, copies too.
  List<Object?> all(VodItem i) => [
        i.kind, i.id, i.name, i.title, i.searchKey, i.categories, i.poster, i.year, i.rating, i.added, i.ext, i.tmdb, i.genreText, i.genres, i.released, i.votes, //
        i.quality?.uhd, i.quality?.dolbyVision, i.quality?.language, i.quality?.label, for (final v in i.versions) all(v),
      ];

  test('a list comes back as it was saved', () {
    final path = '${dir.path}/m.gz', at = DateTime(2026, 12, 23, 1, 30);
    VodStore.write(path, id, list, at);
    final (got, savedAt) = VodStore.read(path, id)!;
    expect(list.items.first.versions, hasLength(2), reason: 'the test covers copies');
    expect([for (final i in got.items) all(i)], [for (final i in list.items) all(i)]);
    expect(got.categories, list.categories);
    expect(got.listed, list.listed);
    expect(got.genres, list.genres);
    expect([for (final i in got.recent) i.id], [for (final i in list.recent) i.id]);
    expect(savedAt, at);
    expect(dir.listSync(), hasLength(1), reason: 'no temporary file left');
  });

  test('a file for something else, a damaged one or none is not used', () {
    final path = '${dir.path}/m.gz';
    expect(VodStore.read(path, id), isNull);
    VodStore.write(path, id, list, DateTime.now());
    expect(VodStore.read(path, const VodListId(VodKind.movie, 'http://p:80', allLanguages: true)), isNull);
    expect(VodStore.read(path, const VodListId(VodKind.series, 'http://p:80', allLanguages: false)), isNull);
    expect(VodStore.read(path, const VodListId(VodKind.movie, 'http://other', allLanguages: false)), isNull);
    final f = File(path);
    f.writeAsBytesSync(f.readAsBytesSync().sublist(0, 60));
    expect(VodStore.read(path, id), isNull);
  });
}
