import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/vod_genres.dart';

void main() {
  List<String> names(List<VodItem> l) => [for (final i in l) i.name];

  group('movies', () {
    const cats = ['EN - NEW RELEASE', 'EN - HORROR', 'ES - PELÍCULAS TERROR', 'IT - WESTERN', 'NETFLIX STAND-UP COMEDY', 'NETFLIX ANIMI', 'SOCCER HOCKEY'];
    VodItem it(String name, int c, [int tmdb = 0]) => VodItem(kind: VodKind.movie, id: name, name: name, categories: [c], tmdb: tmdb);
    final all = VodCatalog(VodKind.movie, cats, [
      it('New', 0, 1),
      it('Nuevo', 2, 1), // the same movie, in Spanish
      it('Unknown', 0, 2),
      it('Scary', 1, 3),
      it('Django', 3, 4),
      it('Jokes', 4, 5),
      it('Ponyo', 5, 6),
      it('Game', 6),
    ]);

    test('by the provider\'s categories, in any language', () {
      final c = VodGenres.sort(all);
      expect(names(c.items), ['New', 'Unknown', 'Scary', 'Django', 'Jokes', 'Ponyo']);
      expect(names(c.inGenre(VodGenre.horror)), ['New', 'Scary']);
      expect(names(c.inGenre(VodGenre.other)), ['Unknown']);
      expect(names(c.inGenre(VodGenre.anime)), ['Ponyo']);
      expect(names(c.inGenre(VodGenre.standup)), ['Jokes']);
      // Italian stays in its own category.
      expect(c.inGenre(VodGenre.western), isEmpty);
      expect(c.listed, [3]);
    });

    test('all languages: the rest stays reachable in its own categories', () {
      final c = VodGenres.sort(all, allLanguages: true);
      expect(c.items, hasLength(8));
      expect(c.listed, [3, 2, 6]);
      expect(names(c.inGenre(VodGenre.horror)), ['New', 'Scary']);
    });

    test('TMDB knows better, except where it has no such genre', () {
      final base = VodGenres.sort(all);
      final c = VodGenres.withTmdb(base, const {
        1: TmdbMovie([28, 53], 'en', 1),
        2: TmdbMovie([18], 'en', 1),
        3: TmdbMovie([], '', 1), // not at TMDB
        4: TmdbMovie([37], 'it', 1),
        5: TmdbMovie([35], 'en', 1),
        6: TmdbMovie([16, 10751], 'ja', 1),
      });
      expect(names(c.inGenre(VodGenre.horror)), ['Scary']);
      expect(names(c.inGenre(VodGenre.action)), ['New']);
      expect(names(c.inGenre(VodGenre.thriller)), ['New']);
      expect(names(c.inGenre(VodGenre.drama)), ['Unknown']);
      expect(c.inGenre(VodGenre.other), isEmpty);
      expect(names(c.inGenre(VodGenre.standup)), ['Jokes']);
      expect(names(c.inGenre(VodGenre.comedy)), ['Jokes']);
      expect(names(c.inGenre(VodGenre.anime)), ['Ponyo']);
      expect(names(c.inGenre(VodGenre.family)), ['Ponyo']);
      expect(c.inGenre(VodGenre.animation), isEmpty);
      expect(c.inGenre(VodGenre.western), isEmpty); // Italian
      expect(c.listed, [3]);
    });
  });

  test('TMDB tells which movies are foreign', () {
    const cats = ['NETFLIX MOVIES', 'IT - WESTERN', 'EN - MANGA/ANIME'];
    VodItem it(String name, int c, int tmdb) => VodItem(kind: VodKind.movie, id: name, name: name, categories: [c], tmdb: tmdb, added: 1);
    final base = VodGenres.sort(VodCatalog(VodKind.movie, cats, [
      it('English', 0, 1), it('Spanish', 0, 2), it('Italian', 0, 3), it('Samurai', 0, 4), it('Ghibli', 0, 5), it('Silent', 0, 6), //
      it('Missing', 0, 7), it('Not asked yet', 0, 8), it('Leone', 1, 9), it('No genre', 0, 10),
    ]));
    const known = {
      1: TmdbMovie([18], 'en', 1),
      2: TmdbMovie([18], 'es', 1),
      3: TmdbMovie([18], 'it', 1),
      4: TmdbMovie([28], 'ja', 1), // live action
      5: TmdbMovie([16], 'ja', 1),
      6: TmdbMovie([18], 'xx', 1),
      7: TmdbMovie([], '', 1),
      9: TmdbMovie([37], 'es', 1), // in the provider's Italian category
      10: TmdbMovie([], 'fr', 1),
    };
    final c = VodGenres.withTmdb(base, known);
    expect(names(c.items), ['English', 'Italian', 'Ghibli', 'Silent', 'Missing', 'Not asked yet', 'Leone']);
    expect(c.recent, hasLength(7));
    expect(c.search('spanish'), isEmpty);
    expect(VodGenres.withTmdb(base, known, allLanguages: true).items, hasLength(10));
  });

  test('shows, by the provider\'s genre text', () {
    const cats = ['ENGLISH SERIES', 'NETFLIX ANIME', 'ITALY SERIE', 'GERMANY ANIME', 'ESPAÑA SERIES'];
    VodItem it(String name, int c, String genre, [int tmdb = 0]) => VodItem(kind: VodKind.series, tmdb: tmdb, id: name, name: name, categories: [c], genreText: genre);
    final c = VodGenres.sort(VodCatalog(VodKind.series, cats, [
      it('EN - Heroes (US)', 0, 'Sci-Fi & Fantasy / Drama'),
      it('EN - Simpsons (US)', 0, 'Animation, Comedy'),
      it('EN - Naruto (JP)', 0, 'Animation / Action & Adventure'),
      it('EN - Bleach', 0, 'Animation'),
      it('DE - Bleach (JP)', 3, 'Animation'),
      it('NF - Disenchantment (US)', 1, 'Animation / Comedy'),
      it('NF - Baki', 1, ''),
      it('NF - Sonic', 1, 'Animation', 77),
      it('ES - Sonic (US)', 4, 'Animation', 77),
      it('EN - Followers (JP)', 0, 'Drama'), // not anime: hidden
      it('EN - Blank', 0, ''),
      it('IT - Marte', 2, 'Drama'),
    ]));
    expect(names(c.inGenre(VodGenre.scifi)), ['EN - Heroes (US)']);
    expect(names(c.inGenre(VodGenre.drama)), ['EN - Heroes (US)']);
    expect(names(c.inGenre(VodGenre.animation)), ['EN - Simpsons (US)', 'NF - Disenchantment (US)', 'NF - Sonic']);
    expect(names(c.items), isNot(contains('EN - Followers (JP)')));
    expect(names(c.inGenre(VodGenre.anime)), ['EN - Naruto (JP)', 'EN - Bleach', 'NF - Baki']);
    expect(names(c.inGenre(VodGenre.other)), ['EN - Blank']);
    expect(c.listed, [2]);
  });

  test('a provider with other category names keeps them', () {
    final all = VodCatalog(VodKind.movie, ['Azione'], [VodItem(kind: VodKind.movie, id: '1', name: 'x', categories: const [0])]);
    for (final every in [false, true]) {
      final c = VodGenres.sort(all, allLanguages: every);
      expect(c.genres, isEmpty);
      expect(c.listed, [0]);
    }
  });
}
