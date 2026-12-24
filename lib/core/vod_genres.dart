import 'vod.dart';
import 'vod_languages.dart';

/// The categories Movies and TV Shows are browsed by. The names are shown.
enum VodGenre {
  action('Action & Adventure'),
  comedy('Comedy'),
  drama('Drama'),
  crime('Crime'),
  thriller('Thriller'),
  mystery('Mystery'),
  horror('Horror'),
  scifi('Sci-Fi & Fantasy'),
  romance('Romance'),
  family('Family & Kids'),
  animation('Animation'),
  anime('Anime'),
  documentary('Documentary'),
  history('History & War'),
  western('Western'),
  music('Music & Concerts'),
  standup('Stand-Up'),
  reality('Reality'),
  talk('Talk, News & Podcasts'),
  sports('Sports & Wrestling'),
  christmas('Christmas'),
  faith('Faith'),
  other('Other');

  const VodGenre(this.label);
  final String label;

  /// A title's genres are a sum of these.
  int get bit => 1 << index;
}

/// What TMDB says about a movie.
class TmdbMovie {
  const TmdbMovie(this.genres, this.language, this.day, {this.released, this.rating = 0, this.votes = 0, this.rev = 0});

  /// TMDB's genre numbers; empty if it doesn't know the movie.
  final List<int> genres;
  final String language; // original language, "en"

  /// When it was looked up, in days since 1970.
  final int day;

  /// 20190531; 0 = TMDB has no date, null = not asked for yet (looked up by
  /// an earlier version).
  final int? released;
  final double rating; // out of 10
  final int votes;

  /// The version of the PC's collection it came with (see TmdbGenres.version).
  final int rev;
}

/// Sorts titles into genres. Pure (no I/O).
///
/// Shows come with a genre. Movies don't: until TMDB has been asked (see
/// tmdb.dart) they get what the provider's categories tell, also those of
/// other-language copies of the same movie ("ES - PELÍCULAS TERROR").
/// Italian titles stay in the provider's own categories.
abstract final class VodGenres {
  /// Names of the provider's categories, in every language it uses.
  static final _names = {
    VodGenre.action: RegExp(r'ACTION|AZIONE|ADVENTURE|AVVENTURA|AVENTURE|AÇÃO|JAMES BOND|MARVEL'),
    VodGenre.comedy: RegExp(r'COMED|COMMED'),
    VodGenre.drama: RegExp(r'\bDRAM'),
    VodGenre.crime: RegExp(r'\bCRIME'),
    VodGenre.thriller: RegExp(r'THRILLER|SUSPENSE'),
    VodGenre.horror: RegExp(r'HORR|TERROR|رعب'),
    VodGenre.scifi: RegExp(r'SCIENCE|FANTAS'),
    VodGenre.romance: RegExp(r'ROMANCE'),
    VodGenre.documentary: RegExp(r'\bDO[CK]U|وثائقي'),
    VodGenre.history: RegExp(r'\bGUERRE|HISTORIQUE'),
    VodGenre.western: RegExp(r'WESTERN'),
    VodGenre.family: RegExp(r'\bKIDS|FAMIL|INFANTIL|ENFANTS|KINDER|DZIECI|DREAMWORKS'),
    VodGenre.animation: RegExp(r'ANIMATION|ANIMACI|ANIMAZ|ANIMAÇ|ANIMEE|DREAMWORKS'),
    VodGenre.christmas: RegExp(r'CHRISTMAS|NAVIDAD|WEIHNACHT|KERST|NOËL'),
  };

  /// Only from the title's own category.
  static final _ownNames = {
    VodGenre.music: RegExp(r'CONCERT|\bMUSIC'),
    VodGenre.standup: RegExp(r'STAND.UP'),
    VodGenre.reality: RegExp(r'\bREALITY'),
    VodGenre.talk: RegExp(r'PODCAST'),
    VodGenre.sports: RegExp(r'\bWWE\b|\bUFC\b|BOXING|WORKOUT|\bFIFA'),
    VodGenre.faith: RegExp(r'BIBLICAL|CHRISTIAN'),
  };

  /// What TMDB has no genre for, so the provider's word stands.
  static final _keep = [VodGenre.standup, VodGenre.sports, VodGenre.christmas, VodGenre.faith, VodGenre.reality, VodGenre.family].fold(0, (m, g) => m | g.bit);

  static final _tmdb = {
    28: VodGenre.action, 12: VodGenre.action, 16: VodGenre.animation, 35: VodGenre.comedy, 80: VodGenre.crime, 99: VodGenre.documentary, //
    18: VodGenre.drama, 10751: VodGenre.family, 14: VodGenre.scifi, 36: VodGenre.history, 27: VodGenre.horror, 10402: VodGenre.music, //
    9648: VodGenre.mystery, 10749: VodGenre.romance, 878: VodGenre.scifi, 53: VodGenre.thriller, 10752: VodGenre.history, 37: VodGenre.western,
  };

  /// Words in the genre text of shows ("Sci-Fi & Fantasy / Drama").
  static final _words = {
    VodGenre.action: RegExp(r'action|adventure'),
    VodGenre.comedy: RegExp(r'comed'),
    VodGenre.drama: RegExp(r'drama|soap'),
    VodGenre.crime: RegExp(r'crime'),
    VodGenre.thriller: RegExp(r'thriller'),
    VodGenre.mystery: RegExp(r'mystery'),
    VodGenre.horror: RegExp(r'horror'),
    VodGenre.scifi: RegExp(r'sci-?fi|science fiction|fantasy'),
    VodGenre.romance: RegExp(r'roman'),
    VodGenre.family: RegExp(r'family|kids|children'),
    VodGenre.animation: RegExp(r'animation'),
    VodGenre.documentary: RegExp(r'documentar|documentry'),
    VodGenre.history: RegExp(r'\bwar\b|histor'),
    VodGenre.western: RegExp(r'western'),
    VodGenre.music: RegExp(r'music'),
    VodGenre.reality: RegExp(r'reality|reailty'),
    VodGenre.talk: RegExp(r'\btalk|\bnews|podcast'),
  };

  static int _match(Map<VodGenre, RegExp> by, String s) {
    var m = 0;
    for (final e in by.entries) {
      if (e.value.hasMatch(s)) m |= e.key.bit;
    }
    return m;
  }

  static int fromText(String genre) => genre.isEmpty ? 0 : _match(_words, genre.toLowerCase());

  /// Applies the language filter (unless [allLanguages]) and gives every
  /// title that isn't Italian its genres.
  static VodCatalog sort(VodCatalog all, {bool allLanguages = false}) {
    final names = [for (final c in all.categories) c.trim().toUpperCase()];
    final kept = [for (final c in all.categories) VodLanguages.keepsCategory(c)];
    final italian = [for (final c in all.categories) VodLanguages.isItalian(c)];
    final cat = allLanguages ? all : VodLanguages.filter(all);
    // A provider with other category names: show those as they are.
    if (!kept.contains(true) || identical(cat, all) && !allLanguages) return all;

    final general = [for (final n in names) _match(_names, n)];
    final own = [for (var i = 0; i < names.length; i++) general[i] | _match(_ownNames, names[i])];
    final movies = all.kind == VodKind.movie;
    final elsewhere = <int, int>{};
    if (movies) {
      for (final it in all.items) {
        if (it.tmdb == 0) continue;
        for (final c in it.categories) {
          if (general[c] != 0) elsewhere[it.tmdb] = (elsewhere[it.tmdb] ?? 0) | general[c];
        }
      }
    }
    final animeNames = movies ? const <String>{} : VodLanguages.animeNames(all);
    // Many shows don't name their country, but another copy often does.
    final countries = <int, String>{};
    if (!movies) {
      for (final it in all.items) {
        if (it.tmdb == 0) continue;
        if (VodLanguages.countryOf(it.name) case final c?) countries[it.tmdb] = c;
      }
    }

    final items = [
      for (final it in cat.items)
        if (it.categories.any((c) => !italian[c] && (kept[c] || !allLanguages)))
          it.withGenres(() {
            var m = 0;
            var anime = false;
            for (final c in it.categories) {
              m |= own[c];
              anime = anime || VodLanguages.isAnime(names[c]);
            }
            if (movies) {
              m |= elsewhere[it.tmdb] ?? 0;
            } else {
              m |= fromText(it.genreText);
              final country = VodLanguages.countryOf(it.name) ?? countries[it.tmdb];
              final drawn = m & VodGenre.animation.bit != 0;
              anime = switch (country) {
                'JP' => anime || drawn,
                null => anime && (drawn || m == 0) || drawn && animeNames.contains(VodLanguages.bare(it.name)),
                _ => false,
              };
            }
            return _finish(m, anime);
          }())
        else
          it,
    ];
    return VodCatalog(all.kind, all.categories, items, listed: [
      for (var i = 0; i < names.length; i++)
        if (italian[i]) i,
      if (allLanguages)
        for (var i = 0; i < names.length; i++)
          if (!italian[i] && !kept[i]) i,
    ]);
  }

  static int _finish(int m, bool anime) {
    if (anime) m = m & ~VodGenre.animation.bit | VodGenre.anime.bit;
    return m == 0 ? VodGenre.other.bit : m;
  }

  /// Languages that stay; '' and 'xx' mean unknown and no dialogue.
  static const _languages = {'en', 'it', 'xx', ''};

  /// [base] (from [sort]) with TMDB's genres where known and, unless
  /// [allLanguages], without the movies made in another language: the
  /// provider's names don't tell those apart. Anime stays.
  static VodCatalog withTmdb(VodCatalog base, Map<int, TmdbMovie> known, {bool allLanguages = false}) {
    if (known.isEmpty) return base;
    if (base.kind == VodKind.series) {
      return base.withItems([for (final it in base.items) known[-it.tmdb] == null ? it : it.withTmdb(known[-it.tmdb]!, it.genres)]);
    }
    final items = <VodItem>[];
    for (final it in base.items) {
      final t = known[it.tmdb];
      if (t == null || it.genres == 0) { // 0: Italian, or not sorted
        items.add(t == null ? it : it.withTmdb(t, 0));
        continue;
      }
      final m = t.genres.isEmpty ? it.genres : _from(t, it.genres);
      if (allLanguages || _languages.contains(t.language) || m & VodGenre.anime.bit != 0) items.add(it.withTmdb(t, m));
    }
    return base.withItems(items);
  }

  static int _from(TmdbMovie t, int before) {
    var m = before & _keep;
    for (final g in t.genres) {
      m |= _tmdb[g]?.bit ?? 0;
    }
    if (m == 0) return before; // only "TV Movie"
    return _finish(m, t.language == 'ja' && t.genres.contains(16));
  }
}
