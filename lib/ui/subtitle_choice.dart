import 'dart:io';

import 'package:media_kit/media_kit.dart';

/// The subtitles last picked, kept across titles and restarts on this device.
/// Off until something is picked: files often mark a track as "default", and
/// mpv would turn that one on again with every title.
class SubtitleChoice {
  static bool _loaded = false;
  static String? _language; // null = off
  static String _title = '';

  static File get _file => Platform.isWindows
      ? File('${Platform.environment['APPDATA']}\\PrivateIPTV\\subtitles.txt')
      : File('${Directory.systemTemp.parent.path}/subtitles.txt'); // app's private data dir

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final lines = await _file.readAsLines();
      if (lines.isEmpty || lines.first == 'off') return;
      _language = lines.first;
      _title = lines.length > 1 ? lines[1] : '';
    } catch (_) {} // never picked
  }

  /// Remembers [t]; null means off.
  static void save(SubtitleTrack? t) {
    remember(t);
    try {
      _file.writeAsStringSync(_language == null ? 'off' : '$_language\n$_title');
    } catch (_) {}
  }

  static void remember(SubtitleTrack? t) {
    _loaded = true;
    _language = t == null ? null : t.language ?? '';
    _title = t?.title ?? '';
  }

  static bool _forced(String? title) => (title ?? '').toLowerCase().contains('forced');

  /// The track of a new title that matches the choice; off if there is none.
  static SubtitleTrack pick(List<SubtitleTrack> tracks) {
    if (_language == null) return SubtitleTrack.no();
    final same = tracks.where((t) => (t.language ?? '') == _language).toList();
    return same.where((t) => (t.title ?? '') == _title).firstOrNull ??
        same.where((t) => _forced(t.title) == _forced(_title)).firstOrNull ??
        SubtitleTrack.no();
  }
}
