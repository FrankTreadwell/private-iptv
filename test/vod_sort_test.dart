import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/vod_genres.dart';

void main() {
  var n = 0;
  int unix(int y, int m, int d) => DateTime.utc(y, m, d).millisecondsSinceEpoch ~/ 1000;
  VodItem it(String name, {int added = 0, int released = 0, double rating = 0, int votes = 0, int tmdb = 0, int genres = 4, VodKind kind = VodKind.movie}) =>
      VodItem(kind: kind, id: '${n++}', name: name, added: added, released: released, rating: rating, votes: votes, tmdb: tmdb, genres: genres);
  List<String> by(VodSort s, List<VodItem> l) => [for (final i in s.apply(l)) i.title];

  test('release date: newest first, unknown last', () {
    expect(
        by(VodSort.released, [
          it('No date', added: unix(2026, 12, 1)),
          it('Old (1995)', added: unix(2026, 12, 2)),
          it('May (2026)', released: 20260531),
          it('Added in June (2026)', added: unix(2026, 6, 10)),
          it('Some day (2026)', added: unix(2027, 1, 1)),
          it('October (2026)', released: 20261001),
        ]),
        ['October', 'Added in June', 'May', 'Some day', 'Old', 'No date']);
  });

  test('highest rated: a single 10 does not win', () {
    expect(
        by(VodSort.rating, [
          it('Unrated'),
          it('One fan', rating: 10, votes: 1),
          it('Classic', rating: 8.7, votes: 20000),
          it('Bad', rating: 3, votes: 5000),
          it('Good', rating: 7.9, votes: 3000),
        ]),
        ['Classic', 'Good', 'One fan', 'Bad', 'Unrated']);
    // Only the provider's ratings: in their own order.
    expect(by(VodSort.rating, [it('b', rating: 6), it('a', rating: 9), it('c', rating: 7)]), ['a', 'c', 'b']);
  });

  test('A to Z: without "The", then numbers', () {
    expect(by(VodSort.title, [it('EN - The Matrix'), it('NF - 1917'), it('4K-EN - Zodiac'), it('EN - An Education'), it('EN - Élite'), it('EN - A')]),
        ['A', 'An Education', 'Élite', 'The Matrix', 'Zodiac', '1917']);
  });

  test('TMDB fills in dates and ratings', () {
    const known = {
      1: TmdbMovie([18], 'en', 1, released: 19950915, rating: 8.1, votes: 900),
      2: TmdbMovie([18], 'en', 1), // from an earlier version: no date yet
      -1: TmdbMovie([18], 'ko', 1, released: 20210917, rating: 7.8, votes: 500),
    };
    final c = VodGenres.withTmdb(
        VodCatalog(VodKind.movie, const [], [
          it('Heat', tmdb: 1, rating: 5),
          it('Other film (2020)', tmdb: 1, rating: 5), // wrong number
          it('Early', tmdb: 2, rating: 5),
          it('Italian', tmdb: 1, genres: 0),
        ]),
        known);
    expect([for (final i in c.items) (i.released, i.year, i.rating, i.votes)], [(19950915, 1995, 8.1, 900), (0, 2020, 5, 0), (0, 0, 5, 0), (19950915, 1995, 8.1, 900)]);
    expect(c.items.last.genres, 0);
    // Shows have their own numbers.
    final s = VodGenres.withTmdb(VodCatalog(VodKind.series, const [], [it('Squid Game', tmdb: 1, kind: VodKind.series)]), known).items.single;
    expect((s.released, s.votes, s.genres), (20210917, 500, 4));
  });
}
