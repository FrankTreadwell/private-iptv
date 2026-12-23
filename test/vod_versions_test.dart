import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/vod_genres.dart';
import 'package:private_iptv/core/vod_versions.dart';

void main() {
  test('titles without labels and years', () {
    const want = {
      '4K-TOP - The Cat in the Hat (2026)': 'The Cat in the Hat',
      '4K-NF - The Adam Project  (2022)': 'The Adam Project',
      'NF - Beckett  (2021) HEVC': 'Beckett',
      'EN-TOP - 79.Braveheart.1995': 'Braveheart',
      'EN-TOP -63.Avengers.Infinity.War.2018': 'Avengers Infinity War',
      'EN-TOP - 212. Logan (2017)': 'Logan',
      'D+ - The Orville (2017) (US)': 'The Orville',
      'EN - Crew  (2024) (EN Subs)': 'Crew',
      'TOP: GOAT (2026)': 'GOAT',
      'NF - 1917': '1917',
      'IT - Shark - Il primo squalo': 'Shark - Il primo squalo',
      'NF - The Child (El niño) (2026)': 'The Child (El niño)',
      'WALL-E (2008)': 'WALL-E',
      'EN - 300': '300',
      'Dahmer - Monster': 'Dahmer - Monster',
      'EN - (US)': 'EN - (US)', // nothing would be left
    };
    expect({for (final n in want.keys) n: VodVersions.title(n)}, want);
    expect(VodVersions.year('NF - Beckett  (2021) HEVC'), 2021);
    expect(VodVersions.year('EN-TOP - 79.Braveheart.1995'), 1995);
    expect(VodVersions.year('NF - 1917'), 0);
  });

  const cats = ['EN - ACTION', 'NETFLIX MOVIES', 'NETFLIX MOVIES ⁴ᴷ ³⁸⁴⁰ᴾ ᴰᵒˡᵇʸ ⱽᶦˢᶦᵒⁿ', 'TOP MOVIES 4K', 'IT - WESTERN'];
  VodItem it(String name, int c, {int tmdb = 0, int genres = 4, int added = 1}) =>
      VodItem(kind: VodKind.movie, id: name, name: name, categories: [c], tmdb: tmdb, genres: genres, added: added);
  List<VodItem> merge(List<VodItem> items, {bool dv = true}) => VodVersions.merge(VodCatalog(VodKind.movie, cats, items), dolbyVision: dv).items;

  test('one entry per title, 4K first', () {
    final all = [
      it('EN - Heat (1995)', 0, tmdb: 1, genres: VodGenre.crime.bit, added: 5),
      it('NF - Other film', 1, tmdb: 2),
      it('NF - Heat', 1, tmdb: 1, genres: VodGenre.other.bit, added: 9),
      it('4K-NF - Heat (1995)', 2, tmdb: 1, genres: VodGenre.drama.bit),
      it('4K-TOP - Heat (1995)', 3), // no number: by title and year
      it('EN - Heat (1986)', 0),
    ];
    final got = merge(all);
    expect([for (final i in got) '${i.title} ${i.year}'], ['Heat 1995', 'Other film 0', 'Heat 1986']);
    final heat = got.first;
    expect([for (final v in heat.versions) v.quality!.label], ['4K Dolby Vision · Netflix', '4K · Blu-ray', 'HD · English', 'HD · Netflix']);
    expect(heat.id, '4K-NF - Heat (1995)');
    expect(heat.added, 9);
    expect(heat.genres, VodGenre.crime.bit | VodGenre.drama.bit);
    expect(got[1].versions, isEmpty);
    // Android shows Dolby Vision in wrong colours.
    expect([for (final v in merge(all, dv: false).first.versions) v.quality!.label], ['4K · Blu-ray', 'HD · English', 'HD · Netflix', '4K Dolby Vision · Netflix']);
    // TMDB's genres reach the joined entry, which keeps its copies.
    expect(heat.withGenres(1).versions, hasLength(4));
  });

  test('a copy under an Italian title comes last; both titles are found', () {
    final got = merge([it('NF - Il gladiatore', 2, tmdb: 1), it('EN - Gladiator (2000)', 0, tmdb: 1), it('EN - Gladiator  (2000)', 0, tmdb: 1)]);
    expect(got.single.title, 'Gladiator');
    expect([for (final v in got.single.versions) v.quality!.label], ['HD · English', 'HD · English (2)', '4K Dolby Vision · Netflix · “Il gladiatore”']);
    expect(VodCatalog(VodKind.movie, cats, got).search('il glad'), hasLength(1));
  });

  test('Italian copies and wrongly numbered films stay apart', () {
    final two = merge([it('EN - Django (1966)', 0, tmdb: 1), it('4K-IT - Django (1966)', 4, tmdb: 1, genres: 0), it('Django (1966)', 4, tmdb: 9, genres: 0)]);
    expect([for (final i in two) i.quality!.badge], ['', '4K · IT', 'IT']);
    expect(merge([it('EN - The Journey (2023)', 0, tmdb: 1), it('EN - Road to Perdition (2002)', 0, tmdb: 1)]), hasLength(2));
  });

  test('episodes a copy lacks come from the next one', () {
    VodEpisode e(String id, int s, int n) => VodEpisode(id: id, season: s, number: n, title: id);
    final got = VodDetails.joinSeasons([
      VodDetails(seasons: {2: [e('4k-2-1', 2, 1), e('4k-2-1b', 2, 1)]}),
      VodDetails(seasons: {1: [e('hd-1-1', 1, 1)], 2: [e('hd-2-1', 2, 1), e('hd-2-2', 2, 2)], 0: [e('hd-0-1', 0, 1)]}),
    ]);
    expect({for (final s in got.entries) s.key: [for (final x in s.value) x.id]}, {1: ['hd-1-1'], 2: ['4k-2-1', '4k-2-1b', 'hd-2-2'], 0: ['hd-0-1']});
    expect(got.keys, [1, 2, 0]);
  });
}
