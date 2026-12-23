import 'package:media_kit/media_kit.dart';

/// Which audio and subtitles a title starts with: its original audio, with
/// English subtitles if that isn't English and none if it is. What is picked
/// by hand counts for that movie or show only, until the app closes.
class TrackChoice {
  TrackChoice._();

  static final _picked = <String, TrackChoice>{};

  /// The hand-picked tracks of [title] (see VodPlayable.choiceKey).
  static TrackChoice of(String title) => _picked[title] ??= TrackChoice._();

  AudioTrack? _audio;
  SubtitleTrack? _subtitle; // SubtitleTrack.no() = switched off by hand

  void pickAudio(AudioTrack t) => _audio = t;
  void pickSubtitle(SubtitleTrack t) => _subtitle = t;

  AudioTrack? audio(List<AudioTrack> tracks, String original) {
    if (_audio case final a?) {
      final lang = language(a.language, a.title);
      final same = tracks.where((t) => language(t.language, t.title) == lang).toList();
      final again = same.where((t) => t.title == a.title).firstOrNull ?? (lang.isEmpty ? null : same.firstOrNull);
      if (again != null) return again;
    }
    return originalAudio(tracks, original);
  }

  SubtitleTrack subtitle(List<SubtitleTrack> tracks, AudioTrack? audio) {
    if (_subtitle case final s?) {
      if (s.id == 'no') return s;
      final lang = language(s.language, s.title);
      final same = tracks.where((t) => language(t.language, t.title) == lang).toList();
      final again = same.where((t) => t.title == s.title).firstOrNull ?? same.where((t) => _forced(t) == _forced(s)).firstOrNull;
      if (again != null) return again;
    }
    return defaultSubtitle(tracks, audio);
  }

  // ---- The rules, without anything picked ----

  static final _original = RegExp(r'\boriginale?\b', caseSensitive: false);
  static final _extra = RegExp(r'comment|descri|visually|\bAD\b|narrat', caseSensitive: false);

  /// The track called "original", else the one in the [original] language
  /// ("ja", empty if unknown), else the file's default. Never a commentary
  /// if there is something else.
  static AudioTrack? originalAudio(List<AudioTrack> tracks, String original) {
    original = language(original, null); // TMDB has "cn" for Cantonese
    int score(AudioTrack t) =>
        (_extra.hasMatch(t.title ?? '') ? 0 : 8) +
        (_original.hasMatch(t.title ?? '') ? 4 : 0) +
        (original.isNotEmpty && language(t.language, t.title) == original ? 2 : 0) +
        (t.isDefault ?? false ? 1 : 0);
    return tracks.isEmpty ? null : tracks.reduce((a, b) => score(b) > score(a) ? b : a);
  }

  /// English subtitles for audio in another language. Off for English, and
  /// if the file doesn't say what the audio is.
  static SubtitleTrack defaultSubtitle(List<SubtitleTrack> tracks, AudioTrack? audio) {
    final spoken = language(audio?.language, audio?.title);
    if (spoken.isEmpty || spoken == 'en') return SubtitleTrack.no();
    int score(SubtitleTrack t) => (_forced(t) ? 0 : 4) + (_extra.hasMatch(t.title ?? '') ? 0 : 2) + (_sdh.hasMatch(t.title ?? '') ? 0 : 1);
    final english = tracks.where((t) => language(t.language, t.title) == 'en').toList();
    return english.isEmpty ? SubtitleTrack.no() : english.reduce((a, b) => score(b) > score(a) ? b : a);
  }

  // "Forced" ones only translate signs and the odd foreign line.
  static final _forcedName = RegExp(r'forced|signs|songs', caseSensitive: false);
  static bool _forced(SubtitleTrack t) => _forcedName.hasMatch(t.title ?? '');
  static final _sdh = RegExp(r'\bSDH\b|\bCC\b|hearing', caseSensitive: false);

  static const _codes = {
    'en': ['eng', 'english'], 'it': ['ita', 'italian', 'italiano'], 'ja': ['jpn', 'jap', 'japanese'], 'ko': ['kor', 'korean'], //
    'fr': ['fre', 'fra', 'french'], 'de': ['ger', 'deu', 'german'], 'es': ['spa', 'spanish', 'castilian'], 'pt': ['por', 'portuguese'], //
    'zh': ['chi', 'zho', 'cmn', 'yue', 'cn', 'chinese', 'mandarin', 'cantonese'], 'hi': ['hin', 'hindi'], 'ru': ['rus', 'russian'], //
    'tr': ['tur', 'turkish'], 'pl': ['pol', 'polish'], 'nl': ['dut', 'nld', 'dutch'], 'sv': ['swe', 'swedish'], 'da': ['dan', 'danish'], //
    'no': ['nor', 'nob', 'nb', 'norwegian'], 'fi': ['fin', 'finnish'], 'ar': ['ara', 'arabic'], 'th': ['tha', 'thai'], 'he': ['heb', 'hebrew'], //
  };
  static final _short = {for (final e in _codes.entries) for (final w in [e.key, ...e.value]) w: e.key};

  /// "eng", "en-US" or a title like "English (Original)" -> "en". Empty if
  /// the file doesn't say; codes not in the list stay as they are.
  static String language(String? code, String? title) {
    final c = (code ?? '').toLowerCase().split(RegExp('[-_]')).first.trim();
    if (c.isNotEmpty && !const {'und', 'unk', 'mis', 'mul', 'zxx', 'qaa'}.contains(c)) return _short[c] ?? c;
    for (final w in (title ?? '').toLowerCase().split(RegExp(r'[^a-z]+'))) {
      if (w.length > 2 && _short[w] != null) return _short[w]!;
    }
    return '';
  }
}
