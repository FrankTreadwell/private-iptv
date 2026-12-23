import 'vod.dart';

/// Leaves only English and Italian titles and Japanese anime. Pure (no I/O).
///
/// Providers send no language, only names, so this goes by the category
/// ("EN - DRAMA", "ITALY SERIE", "NETFLIX SERIES") and, inside those, by the
/// country many shows end with: "NF - Dark (DE)". Unknown categories are
/// hidden. A foreign movie in a mixed category carries no mark; those go once
/// TMDB has told their language (VodGenres.withTmdb).
abstract final class VodLanguages {
  static final _own = RegExp(r'^(EN|UK|US|IT) ?[-|:]|^(ENGLISH|ITALY|ITALIAN)\b');
  static final _italian = RegExp(r'^IT ?[-|:]|^(ITALY|ITALIAN)\b');

  /// Streaming services and studios, whose categories name no language.
  /// The recorded games ("SOCCER HOCKEY") are left out on purpose.
  static final _mixed = RegExp(r'^(TOP|NETFLIX|AMAZON|JAMES BOND|DISNEY|APPLE|DISCOVERY|HBO|SKY|SHOWTIME|PARAMOUNT|PEACOCK|NICKELODEON|'
      r'VIAPLAY|DREAMWORKS|UNIVERSAL|MARVEL|CHRISTIAN|CRUNCHYROLL|FIFA)(?![\p{L}\p{N}])', unicode: true);
  static final _foreign = RegExp(r'ASIA|MENA|ÍSLANDS|POLSKA|\((TR|NL|FR|DE|ES|AR)\)');

  static final _anime = RegExp(r'\bANIM[EI]\b|\bMANGA\b|CRUNCHYROLL|انمي|انیمه');
  static final _kids = RegExp(r'\bKIDS\b|ADULT.SWIM');

  static bool isItalian(String name) => _italian.hasMatch(name.trim().toUpperCase());
  static bool isAnime(String upperName) => _anime.hasMatch(upperName);

  /// The "US" of "NF - Ozark (2017) (US)".
  static String? countryOf(String name) => _country.firstMatch(name)?.group(1);

  /// The language of that country ("en"); empty if it isn't clear.
  static String spokenIn(String name) => _spoken[countryOf(name)] ?? '';
  static const _spoken = {
    'US': 'en', 'GB': 'en', 'UK': 'en', 'AU': 'en', 'NZ': 'en', 'IE': 'en', 'CA': 'en', 'IT': 'it', 'JP': 'ja', 'KR': 'ko', 'FR': 'fr', //
    'DE': 'de', 'AT': 'de', 'ES': 'es', 'MX': 'es', 'AR': 'es', 'CO': 'es', 'BR': 'pt', 'PT': 'pt', 'TR': 'tr', 'SE': 'sv', 'NO': 'no', //
    'DK': 'da', 'PL': 'pl', 'NL': 'nl', 'CN': 'zh', 'TW': 'zh', 'TH': 'th',
  };

  static final _country = RegExp(r'\(([A-Z]{2})\)\s*$');
  static const _countries = {'US', 'GB', 'UK', 'CA', 'AU', 'NZ', 'IE', 'ZA', 'IT'};

  static bool keepsCategory(String name) {
    final c = name.trim().toUpperCase();
    return (_own.hasMatch(c) || _mixed.hasMatch(c)) && !_foreign.hasMatch(c);
  }

  /// "NF - Naruto (2002) (JP)" -> "naruto", to find a show under other labels.
  static String bare(String name) =>
      foldTitle(name.replaceFirst(RegExp(r'^.{0,12}?\s-\s*'), '').replaceAll(RegExp(r'\([^)]*\)'), ''));

  /// Every anime the provider has in any language: tells Japanese anime from
  /// Japanese live action where the category doesn't.
  static Set<String> animeNames(VodCatalog all) => {
        for (var i = 0; i < all.categories.length; i++)
          if (isAnime(all.categories[i].toUpperCase()))
            for (final it in all.inCategory(i)) bare(it.name),
      }..remove('');

  static VodCatalog filter(VodCatalog all) {
    final names = [for (final c in all.categories) c.trim().toUpperCase()];
    final keep = [for (final c in all.categories) keepsCategory(c)];
    final anime = animeNames(all);

    bool wanted(VodItem it, int c) {
      if (keep[c] && _italian.hasMatch(names[c])) return true;
      final country = countryOf(it.name);
      if (country == 'JP') {
        return keep[c] && (_anime.hasMatch(names[c]) || _kids.hasMatch(names[c])) ||
            (keep[c] || _mixed.hasMatch(names[c])) && (it.genreText.toLowerCase().contains('animation') || anime.contains(bare(it.name)));
      }
      if (!keep[c]) return false;
      // Children's shows from elsewhere are the English dubs.
      return country == null || _countries.contains(country) || _kids.hasMatch(names[c]);
    }

    final items = <VodItem>[];
    for (final it in all.items) {
      if (it.categories.isEmpty) {
        items.add(it);
        continue;
      }
      final cs = [for (final c in it.categories) if (wanted(it, c)) c];
      if (cs.isEmpty) continue;
      items.add(cs.length == it.categories.length ? it : it.inCategories(cs));
    }
    // Another provider may name its categories differently: better too much
    // than an empty section.
    return items.isEmpty ? all : VodCatalog(all.kind, all.categories, items);
  }
}
