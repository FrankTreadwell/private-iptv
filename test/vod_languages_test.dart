import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/vod.dart';
import 'package:private_iptv/core/vod_languages.dart';

void main() {
  test('categories', () {
    for (final c in ['EN - DRAMA', 'ENGLISH SERIES', 'IT - ANIME', 'ITALY SERIE ⁴ᴷ', 'EN - ITALIAN SUB ENG', 'NETFLIX  SERIES', 'DISNEY+ SERIES', //
      'APPLE+ KIDS', 'HBO MAX (ADULT SWIM)', 'CRUNCHYROLL SERIES (MULTI-SUBS)', 'EN - MANGA/ANIME', 'PARAMOUNT+']) {
      expect(VodLanguages.keepsCategory(c), true, reason: c);
    }
    for (final c in ['IN - EN HINDI', 'INDIA EN DUBBED', 'SO - HOLLYWOOD', 'HEBREW EN SERIES', 'ENGLISH SERIES (TR)', 'NETFLIX ASIA', 'VIAPLAY ÍSLANDS RÖÐ', //
      'VIAPLAY POLSKA SERIA', 'DISCOVERY+ SERIES MENA', 'GERMANY NETFLIX', 'ES - NETFLIX', 'JP - NETFLIX', 'GERMANY ANIME', 'مسلسلات انمي مترجمة', 'UFC ARABIA',
      'SOMALIA ENGLISH SERIES', 'NORDIC NETFLIX', 'EX - MOVIES', 'LA - ANIME', 'SOCCER HOCKEY', 'SOCCER FORMULA 1']) {
      expect(VodLanguages.keepsCategory(c), false, reason: c);
    }
  });

  test('titles', () {
    const cats = ['NETFLIX SERIES', 'NETFLIX ASIA', 'ENGLISH KIDS', 'ITALY SERIE', 'GERMANY ANIME', 'NETFLIX ANIME'];
    VodItem it(String name, List<int> c) => VodItem(kind: VodKind.series, id: name, name: name, categories: c);
    final out = VodLanguages.filter(VodCatalog(VodKind.series, cats, [
      it('NF - Ozark (2017) (US)', [0]),
      it('NF - Untagged', [0]),
      it('NF - Dark (DE)', [0]),
      it('NF - Suburra (IT)', [0]),
      it('NF - Followers (JP)', [0]), // live action
      it('NF - Edens Zero (JP)', [0]), // anime: also under GERMANY ANIME
      it('NF - Komi Can’t Communicate (JP)', [1]),
      it('NF - Kingdom (KR)', [1]),
      it('EN - Miraculous (FR)', [2]),
      it('IT - Marte (DE)', [3]),
      it('DE - Edens Zero (2021)', [4]),
      it("DE - Komi Can't Communicate", [4]),
      it('NF - Baki (JP)', [5]),
      it('NF - Both (US)', [0, 4]),
    ]));
    expect(out.items.map((i) => i.name), [
      'NF - Ozark (2017) (US)', 'NF - Untagged', 'NF - Suburra (IT)', 'NF - Edens Zero (JP)', 'NF - Komi Can’t Communicate (JP)', //
      'EN - Miraculous (FR)', 'IT - Marte (DE)', 'NF - Baki (JP)', 'NF - Both (US)',
    ]);
    expect(out.inCategory(4), isEmpty);
    expect(out.items.last.categories, [0]);
  });

  test('a provider with other category names is left alone', () {
    final all = VodCatalog(VodKind.movie, ['Azione'], [VodItem(kind: VodKind.movie, id: '1', name: 'x', categories: const [0])]);
    expect(identical(VodLanguages.filter(all), all), true);
  });

  test('the language of a show, by the country in its name', () {
    expect(VodLanguages.spokenIn('NF - Squid Game (2021) (KR)'), 'ko');
    expect(VodLanguages.spokenIn('EN - Friends (US)'), 'en');
    expect(VodLanguages.spokenIn('NF - Heat (1995)'), '');
  });
}
