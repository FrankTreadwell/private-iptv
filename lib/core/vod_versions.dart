import 'dart:io';

import 'vod.dart';
import 'vod_languages.dart';

/// Titles without the provider's labels, and one entry per title instead of
/// one per copy. Pure (no I/O).
abstract final class VodVersions {
  // "NF - ", "4K-NF - ", "EN-TOP -", "VP -The", "D+ - ": capitals, and a
  // space on at least one side of the dash (so not "WALL-E").
  static final _label = RegExp(r'^\s*(?:Nf|[\p{Lu}\d+]{1,5}(?:-[\p{Lu}\d+]{1,5}){0,2})(?:\s+-\s*|-\s+)', unicode: true);
  static final _colonLabel = RegExp(r'^\s*(?:TOP|NF|AMZ|EN|IT):\s+');
  static final _top = RegExp(r'^\s*(?:4K-)?EN-TOP\b');
  static final _rank = RegExp(r'^\d{1,3}\.\s*');
  static final _dottedYear = RegExp(r'\.((?:18|19|20)\d\d)$');

  /// "(2019)", "(US)", "(EN Subs)", "HEVC" at the end.
  static final _tail = RegExp(r'\s*(?:\((?:(?:18|19|20)\d\d|[A-Z]{2,3}|(?:EN|MULTI)[ -]?SUBS?)\)|\bHEVC)\s*$', caseSensitive: true);
  static final _tailSubs = RegExp(r'\s*\((?:EN|MULTI)[ -]?Subs?\)\s*$', caseSensitive: false);
  static final _year = RegExp(r'\(((?:18|19|20)\d\d)\)');

  /// "4K-NF - The Adam Project  (2022)" -> "The Adam Project".
  static String title(String name) {
    var s = name.replaceFirst(_label, '');
    if (s == name) s = name.replaceFirst(_colonLabel, '');
    if (_top.hasMatch(name)) {
      s = s.replaceFirst(_rank, '');
      if (_dottedYear.hasMatch(s)) s = s.replaceFirst(_dottedYear, '').replaceAll('.', ' ');
    }
    for (var before = ''; before != s;) {
      before = s;
      s = s.replaceFirst(_tail, '').replaceFirst(_tailSubs, '');
    }
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.isEmpty ? name.trim() : s;
  }

  /// The year in a name, 0 if there is none.
  static int year(String name) => int.parse(_year.allMatches(name).lastOrNull?.group(1) ?? (_top.hasMatch(name) ? _dottedYear.firstMatch(name)?.group(1) : null) ?? '0');

  static final _name4k = RegExp(r'^\s*4[KM]-');
  static final _cat4k = RegExp(r'⁴ᴷ|\b4K\b|3840');
  static final _catDv = RegExp(r'ⱽ[ᶦᴵ]ˢ|ᴰⱽ|\bDV\b');
  static final _catAudio = RegExp(r'ᴬᵁᴰᴵᴼ|DOLBY AUDIO');

  static const _sources = {
    'NF': 'Netflix', 'AMZ': 'Amazon', 'D+': 'Disney+', 'A+': 'Apple TV+', 'MAX': 'HBO Max', 'P+': 'Paramount+', 'PCOK': 'Peacock', 'SKY': 'Sky', //
    'SHWT': 'Showtime', 'VP': 'Viaplay', 'NICK': 'Nickelodeon', 'UNV': 'Universal', 'PRMT': 'Paramount', 'MRVL': 'Marvel', 'DSC+': 'Discovery+', //
    'CR': 'Crunchyroll', 'DWA': 'DreamWorks', 'TOP': 'Blu-ray', 'EN': 'English', 'IT': 'Italian',
  };

  static VodQuality _quality(VodItem it, List<String> categories) {
    final cats = [for (final c in it.categories) categories[c]];
    bool cat(RegExp r) => cats.any(r.hasMatch);
    final uhd = _name4k.hasMatch(it.name) || cat(_cat4k);
    final dv = cat(_catDv);
    final label = _label.firstMatch(it.name)?.group(0)?.trim() ?? '';
    final parts = label.replaceAll(RegExp(r'[\s-]+$'), '').split('-');
    final source = parts.map((p) => _sources[p]).nonNulls.firstOrNull;
    final language = it.genres != 0
        ? ''
        : cats.any(VodLanguages.isItalian)
            ? 'IT'
            : parts.firstWhere((p) => !_name4k.hasMatch('$p-'), orElse: () => '');
    return VodQuality(uhd: uhd, dolbyVision: dv, language: language, label: [
      uhd ? (dv ? '4K Dolby Vision' : '4K') : 'HD',
      if (source != null) source,
      if (cat(_catAudio)) 'Dolby Audio',
      if (it.name.contains('HEVC')) 'HEVC',
      if (_tailSubs.hasMatch(it.name)) 'subtitles',
    ].join(' · '));
  }

  /// 4K first. Android shows Dolby Vision in wrong colours (see README), so
  /// there it comes last.
  static int _rankOf(VodQuality q, bool goodDv) => q.dolbyVision && !goodDv ? 2 : (q.uhd ? 0 : 1);

  /// Joins the copies of a title. They share a TMDB number, or a title and a
  /// year. Italian copies are kept apart from the rest, and titles in other
  /// provider categories ("Show all languages") are joined within one only.
  static VodCatalog merge(VodCatalog cat, {bool? dolbyVision}) {
    final goodDv = dolbyVision ?? !Platform.isAndroid;
    final italian = [for (final c in cat.categories) VodLanguages.isItalian(c)];
    String block(VodItem it) => it.genres != 0
        ? 'g'
        : it.categories.any((c) => italian[c])
            ? 'it'
            : 'c${it.categories.firstOrNull}';

    final groups = <List<VodItem>>[];
    final byId = <String, List<List<VodItem>>>{}, byTitle = <String, List<VodItem>>{};
    String? titleKey(VodItem it, String b) {
      return it.year == 0 || it.searchKey.isEmpty ? null : '$b|${it.year}|${it.searchKey}';
    }

    final rest = <VodItem>[];
    final at = <VodItem, int>{}; // to keep the provider's order
    for (final (i, it) in cat.items.indexed) {
      at[it] = i;
      if (it.tmdb == 0) {
        rest.add(it);
        continue;
      }
      final b = block(it);
      final same = byId.putIfAbsent('$b|${it.tmdb}', () => []);
      var g = same.where((g) => !_mixedUp(g.first, it)).firstOrNull;
      if (g == null) {
        same.add(g = []);
        groups.add(g);
      }
      g.add(it);
      if (titleKey(it, b) case final k?) byTitle.putIfAbsent(k, () => g!);
    }
    for (final it in rest) {
      final k = titleKey(it, block(it));
      final g = k == null ? null : byTitle[k];
      if (g != null) {
        g.add(it);
      } else {
        final n = [it];
        groups.add(n);
        if (k != null) byTitle[k] = n;
      }
    }
    int first(List<VodItem> g) => g.map((it) => at[it]!).reduce((a, b) => a < b ? a : b);
    final order = {for (final g in groups) g: first(g)};
    groups.sort((a, b) => order[a]!.compareTo(order[b]!));
    return cat.withItems([for (final g in groups) _join(g, cat.categories, goodDv, at)]);
  }

  static Set<String> _words(VodItem it) => it.searchKey.split(' ').where((w) => w.length > 2).toSet();

  /// Nothing in common, as "Il gladiatore" and "Gladiator".
  static bool _otherTitle(VodItem a, VodItem b) => a.searchKey != b.searchKey && _words(a).intersection(_words(b)).isEmpty;

  /// Two films under one number: the provider got it wrong.
  static bool _mixedUp(VodItem a, VodItem b) => a.year > 0 && b.year > 0 && (a.year - b.year).abs() > 2 && _otherTitle(a, b);

  static final _english = RegExp(r'^\s*(?:4K-)?EN\b');

  /// The copy whose title to show: the title most copies have, then an
  /// English copy's, then the first.
  static VodItem _named(List<VodItem> g) {
    final count = <String, int>{};
    for (final it in g) {
      count[it.searchKey] = (count[it.searchKey] ?? 0) + 1;
    }
    int score(VodItem it) => count[it.searchKey]! * 2 + (_english.hasMatch(it.name) ? 1 : 0);
    return g.reduce((a, b) => score(b) > score(a) ? b : a);
  }

  static VodItem _join(List<VodItem> g, List<String> categories, bool goodDv, Map<VodItem, int> at) {
    if (g.length == 1) return g.first.withQuality(_quality(g.first, categories));
    final named = _named(g);
    // A copy under another title is probably dubbed: only if nothing else is left.
    final all = [for (final it in g) (it: it, q: _quality(it, categories), other: _otherTitle(it, named))]
      ..sort((a, b) {
        if (a.other != b.other) return a.other ? 1 : -1;
        final x = _rankOf(a.q, goodDv), y = _rankOf(b.q, goodDv);
        return x != y ? x.compareTo(y) : at[a.it]!.compareTo(at[b.it]!);
      });
    final used = <String, int>{};
    return VodItem.joined([
      for (final (:it, :q, :other) in all)
        it.withQuality(q.named(() {
          final label = other ? '${q.label} · “${it.title}”' : q.label;
          final n = used[label] = (used[label] ?? 0) + 1;
          return n == 1 ? label : '$label ($n)';
        }())),
    ], title: named.title);
  }
}

class VodQuality {
  const VodQuality({required this.uhd, this.dolbyVision = false, this.language = '', required this.label});
  final bool uhd, dolbyVision;

  /// "IT" for titles kept outside the genres: without the label in the title
  /// they would look the same as the English copy.
  final String language;

  /// "4K · Netflix".
  final String label;

  /// For the poster's corner: "4K", "IT", "4K · IT" or nothing.
  String get badge => [if (uhd) '4K', if (language.isNotEmpty) language].join(' · ');
  String get short => uhd ? '4K' : 'HD';
  VodQuality named(String label) => VodQuality(uhd: uhd, dolbyVision: dolbyVision, language: language, label: label);
}
