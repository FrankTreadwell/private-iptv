import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/watch_history.dart';

VodEpisode ep(int s, int n) => VodEpisode(id: '$s$n', season: s, number: n, title: 'E$n');
Duration min(num m) => Duration(seconds: (m * 60).round());

void main() {
  final app = AppController.instance;
  final h = WatchHistory.instance;
  final heat = VodItem(kind: VodKind.movie, id: '1', name: 'EN - Heat (1995)', tmdb: 949);
  final ran = VodItem(kind: VodKind.movie, id: '2', name: 'EN - Ran (1985)');
  final show = VodItem(kind: VodKind.series, id: '1', name: 'EN - Lost', tmdb: 7);
  final movies = VodCatalog(VodKind.movie, const [], [heat, ran]), shows = VodCatalog(VodKind.series, const [], [show]);
  final all = [ep(1, 1), ep(1, 2), ep(2, 1), ep(0, 1)]; // specials last

  setUp(() {
    app.settings = Settings(profiles: [Profile(id: 'a', name: 'A'), Profile(id: 'b', name: 'B')])..activeProfileId = 'a';
    h.clear();
  });
  tearDown(() {
    h
      ..clear()
      ..file = null;
    app.settings = Settings();
  });

  test('the next episode, never into or out of the specials', () {
    expect(VodEpisode.after(all, 1, 1)!.id, '12');
    expect(VodEpisode.after(all, 1, 2)!.id, '21');
    expect(VodEpisode.after(all, 2, 1), isNull);
    expect(VodEpisode.after(all, 0, 1), isNull);
    var list = all.sublist(0, 2);
    final p = VodPlayable.episode(show, ep(1, 1), original: 'ja', episodes: () => list);
    final second = p.next()!;
    expect((second.id, second.original, second.choiceKey == p.choiceKey), ('12', 'ja', true));
    expect(second.next(), isNull);
    list = all; // another copy was loaded meanwhile
    expect(second.next()!.id, '21');
  });

  test('a movie: a look does not count, then it can be resumed, then it is watched', () {
    final r = h.recorder(heat);
    r.update(min(0.5), min(100), settle: true);
    r.update(min(40), Duration.zero, settle: true); // nothing loaded yet
    expect(h.movie(heat), isNull);
    r.update(min(40), min(100), settle: true);
    expect(h.movie(heat)!.position, min(40));
    expect(h.continueWatching(movies).single.caption, '60 min left');
    r.update(min(93), min(100), settle: true);
    expect((h.movie(heat)!.done, h.movie(heat)!.started), (true, false));
    expect(h.continueWatching(movies), isEmpty);
    r.update(min(20), min(100), settle: true); // again
    expect((h.movie(heat)!.done, h.movie(heat)!.position), (true, min(20)));
  });

  test('while playing it is noted now and then, not all the time', () {
    final r = h.recorder(heat);
    r.update(min(2), min(100));
    final rev = h.revision;
    r.update(min(2.1), min(100));
    expect(h.revision, rev);
    r.update(min(2.2), min(100), settle: true);
    expect(h.movie(heat)!.position, min(2.2));
  });

  test('a show goes on with the episode left, then the one after it', () {
    expect(h.upNext(show, all)!.id, '11');
    h.recorder(show, episode: all[1]).update(min(10), min(45), next: all[2], settle: true);
    expect(h.upNext(show, all)!.id, '12');
    expect(h.continueWatching(shows).single.caption, 'S1 E2 · 35 min left');
    h.recorder(show, episode: all[1]).update(min(44), min(45), next: all[2], settle: true);
    expect(h.upNext(show, all)!.id, '21');
    expect(h.continueWatching(shows).single.caption, 'S2 E1 · Next episode');
    h.recorder(show, episode: all[2]).update(min(45), min(45), settle: true);
    expect(h.continueWatching(shows), isEmpty);
    expect(h.upNext(show, [...all, ep(2, 2)])!.id, '22', reason: 'a new one came out');
  });

  test('marking by hand, and taking out of Continue watching until it is played again', () {
    h.setWatched(show, true, episode: all[0], next: all[1]);
    expect(h.episode(show, 1, 1)!.done, isTrue);
    expect(h.inContinue(show), isTrue);
    h.removeFromContinue(show);
    expect(h.inContinue(show), isFalse);
    expect(h.upNext(show, all)!.id, '12');
    h.setWatched(show, true, episode: all[1], next: all[2]);
    expect(h.inContinue(show), isTrue);
    h.setWatched(show, false, episode: all[1]);
    expect(h.episode(show, 1, 2)!.done, isFalse);
    expect(h.upNext(show, all)!.id, '12');
  });

  test('favorites: newest first, per profile, and kept when the provider gives other ids or a TMDB number', () {
    h
      ..toggleFavorite(ran)
      ..toggleFavorite(heat);
    // The same millisecond is possible: both are there either way.
    expect(h.favorites(movies).toSet(), {ran, heat});
    final later = VodCatalog(VodKind.movie, const [], [
      VodItem(kind: VodKind.movie, id: '900', name: '4K-NF - Heat (1995)', tmdb: 949),
      VodItem(kind: VodKind.movie, id: '901', name: 'EN - Ran (1985)', tmdb: 11645),
    ]);
    expect(h.favorites(later).map((m) => m.id).toSet(), {'900', '901'});
    h.toggleFavorite(later.items[1]);
    expect(h.isFavorite(ran), isFalse);
    app.settings.activeProfileId = 'b';
    expect(h.isFavorite(heat), isFalse);
    expect(h.favorites(movies), isEmpty);
  });

  /// What [f] leaves behind on a device that knew [had].
  Future<(String, Map<String, Object?>?)> device(String? had, void Function() f) async {
    h.clear();
    h.attach(() {}, device: true);
    if (had != null) await h.receive(had);
    f();
    return (h.encode(), h.pending);
  }

  test('changes from two devices come together whatever their order', () async {
    final (_, tv) = await device(null, () => h.recorder(heat).update(min(30), min(100), settle: true));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final (_, phone) = await device(null, () {
      h.recorder(heat).update(min(50), min(100), settle: true);
      h.toggleFavorite(ran);
    });
    final results = <String>{};
    for (final order in [[tv, phone], [phone, tv, phone]]) {
      h.clear();
      var sent = 0;
      h.attach(() => sent++, device: false);
      for (final p in order) {
        await h.mergeFromDevice(jsonDecode(jsonEncode(p)));
      }
      expect(h.movie(heat)!.position, min(50));
      expect(h.isFavorite(ran), isTrue);
      expect(h.pending, isNull);
      expect(sent, order.length == 2 ? 2 : 1, reason: 'nothing new: devices are not woken');
      results.add(jsonEncode((jsonDecode(h.encode())['profiles']['a'] as Map).entries.map((e) => '$e').toList()..sort()));
    }
    expect(results, hasLength(1));
  });

  test('a device sends its changes until the PC has them, and everything to a PC that lost its file', () async {
    final (doc, pending) = await device(null, () => h.toggleFavorite(heat));
    expect(pending, isNotNull);
    await h.receive('{"v":1,"profiles":{}}');
    expect(h.pending, isNotNull);
    expect(h.isFavorite(heat), isTrue);
    await h.receive(doc);
    expect(h.pending, isNull);
    await h.receive('{"v":1,"profiles":{}}');
    expect(h.pending, pending);
  });

  test('a change counts even if this clock is behind', () async {
    final ahead = DateTime.now().add(const Duration(hours: 3)).millisecondsSinceEpoch;
    await h.receive('{"v":1,"profiles":{"a":{"f|m||t949":[$ahead,1],"w|s||t7|1.1":[$ahead,600,2700,0]}}}');
    h
      ..toggleFavorite(heat)
      ..removeFromContinue(show);
    expect(h.isFavorite(heat), isFalse);
    expect(h.inContinue(show), isFalse);
  });

  test('nonsense is ignored', () async {
    await h.mergeFromDevice({
      'a': {'f|m||t949': 'x', 'w|m||t949': <int>[], 'w|s||t7': [5, 1, 1, 0], 'w|s||t7|x.y': [5, 1, 1, 0], 'zzz': [1], 'f|m||t1': [1.5]},
      'b': 3,
    });
    expect(h.movie(heat), isNull);
    expect(h.continueWatching(shows), isEmpty);
    expect(h.upNext(show, all)!.id, '11');
  });

  group('the file', () {
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('watched');
      h.file = File('${dir.path}/watched.json');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('survives a restart, with what the PC still has to get', () async {
      h.attach(() {}, device: true);
      for (var i = 0; i < 5; i++) {
        h.toggleFavorite(heat); // saves overlap
      }
      await h.flush();
      final pending = h.pending;
      h.clear();
      expect(h.isFavorite(heat), isFalse);
      await h.load();
      expect(h.isFavorite(heat), isTrue);
      expect(h.pending, pending);
      expect(h.saveError.value, isNull);
    });

    test('a damaged one is replaced by the copy from before; a change made first does not erase it', () async {
      h.toggleFavorite(heat);
      await h.flush();
      h.toggleFavorite(ran);
      await h.flush();
      h.file!.writeAsStringSync('{"v":1,"pro');
      h.clear();
      h.recorder(show, episode: all[0]).update(min(10), min(45), settle: true); // before load
      await h.flush();
      expect(h.isFavorite(heat), isTrue);
      expect(h.inContinue(show), isTrue);
    });

    test('a failed save is reported', () async {
      h.file = File('${dir.path}/file/watched.json');
      File('${dir.path}/file').writeAsStringSync('');
      h.toggleFavorite(heat);
      await h.flush();
      expect(h.saveError.value, contains('could not be saved'));
      expect(h.isFavorite(heat), isTrue);
    });
  });
}
