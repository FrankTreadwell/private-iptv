import 'dart:io';

import 'package:media_kit/media_kit.dart';

/// Lip sync: a per-device audio delay, kept across channels, titles and
/// restarts. (TVs and soundbars add their own audio processing delay that the
/// player can't see.)
class LipSync {
  static double? _delay;
  static double get delay => _delay ?? 0;

  static File get _file => Platform.isWindows
      ? File('${Platform.environment['APPDATA']}\\PrivateIPTV\\audio_delay.txt')
      : File('${Directory.systemTemp.parent.path}/audio_delay.txt'); // app's private data dir

  static Future<void> apply(Player player) async {
    if (_delay == null) {
      try {
        _delay = double.tryParse((await _file.readAsString()).trim()) ?? 0;
      } catch (_) {
        _delay = 0;
      }
    }
    final np = player.platform;
    if (np is NativePlayer) await np.setProperty('audio-delay', _delay!.toStringAsFixed(2));
  }

  static void nudge(Player player, double d) {
    _delay = ((delay + d) * 100).roundToDouble() / 100;
    apply(player);
    try {
      _file.writeAsStringSync(_delay!.toStringAsFixed(2));
    } catch (_) {}
  }

  /// "Sound 50 ms later", or null when there is no delay.
  static String? get label => delay == 0 ? null : 'Sound ${(delay.abs() * 1000).round()} ms ${delay < 0 ? 'earlier' : 'later'}';
}
