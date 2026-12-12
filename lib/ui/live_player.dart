import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_controller.dart';
import '../core/gateway.dart';
import '../core/m3u.dart';

/// The only protocols mpv may open (enforcement layer 4, see [PlayerScreen]).
const kMpvProtocolWhitelist = ['http', 'https', 'tcp', 'tls', 'crypto', 'httpproxy', 'data'];

/// One mpv instance configured for VPN-only live TV.
///
/// The guide owns one and hands it to the full-screen player, so the channel
/// playing in the preview carries on without reloading when you go full
/// screen, and keeps playing in the preview when you come back.
///
/// Enforcement: the protocol whitelist, mpv's http-proxy set to the gateway,
/// and callers only ever open gateway URLs (`Gateway.stream`).
class LivePlayer {
  LivePlayer() {
    _all.add(this);
  }

  static final bool _android = Platform.isAndroid;

  /// Every player not yet disposed (the guide preview, full-screen players).
  static final _all = <LivePlayer>{};

  /// Set while the window is in the tray, for players that were playing.
  bool _resumeOnShow = false;

  /// Windows: the window went to the tray. The app keeps running for sync,
  /// but nobody is watching, so stop streaming.
  static Future<void> stopAllForTray() async {
    for (final p in _all.toList()) {
      if (p.current == null || !(p.player.state.playing || p.player.state.buffering)) continue;
      p._resumeOnShow = true;
      await p.player.stop(); // keeps [current] so it can come back
    }
  }

  /// The window is back: reopen what was playing, live (not a stale pause).
  static Future<void> resumeAfterTray() async {
    final app = AppController.instance;
    for (final p in _all.toList()) {
      final ch = p.current;
      if (!p._resumeOnShow || ch == null) continue;
      p._resumeOnShow = false;
      final gw = app.gateway;
      if (!app.vpnUp || gw == null) continue; // the player screens show "blocked"
      try {
        await p.open(ch, gw.stream(ch.url));
      } catch (_) {}
    }
  }

  final Player player = Player(
    configuration: PlayerConfiguration(
      protocolWhitelist: kMpvProtocolWhitelist,
      // Phones/TVs have far less RAM than a PC; a smaller stream buffer is enough for live TV.
      bufferSize: (_android ? 8 : 32) * 1024 * 1024,
      logLevel: MPVLogLevel.error,
    ),
  );

  /// Android: MediaCodec decodes into an AImageReader and mpv draws the frame
  /// on the GPU without copying it (hwdec=mediacodec with vo=gpu). The
  /// default, mediacodec-copy, copies every frame back to the CPU, which
  /// stutters on TV chips at 1080p60.
  ///
  /// Not vo=mediacodec_embed: it hands the decoder's raw buffer to Flutter's
  /// texture, which ignores the buffer's crop. Decoders that pad a 720p frame
  /// into a 1920x1088 buffer (Google TV Streamer) then show the picture in
  /// one corner with the rest green. mpv applies the crop itself.
  late final VideoController video = VideoController(
    player,
    configuration: _android
        ? const VideoControllerConfiguration(vo: 'gpu', hwdec: 'mediacodec')
        : const VideoControllerConfiguration(enableHardwareAcceleration: true),
  );

  /// The channel last opened (set before the stream starts).
  Channel? current;

  /// Completes once the mpv properties are set.
  late final Future<void> ready = _configure();

  /// True if [ch] is the open channel and it is playing or still loading.
  bool isOn(Channel ch) => current?.url == ch.url && (player.state.playing || player.state.buffering);

  Future<void> _configure() async {
    final np = player.platform;
    if (np is! NativePlayer) return;
    final gw = AppController.instance.gateway;
    final props = <String, String>{
      'ytdl': 'no',
      if (gw != null) 'http-proxy': gw.proxyUrl,
      'network-timeout': '20',
      'cache': 'yes',
      'cache-secs': '20',
      'demuxer-readahead-secs': '10',
      'demuxer-max-bytes': _android ? '32MiB' : '64MiB',
      'demuxer-max-back-bytes': _android ? '4MiB' : '16MiB',
      'hls-bitrate': 'max',
      'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
      if (!_android) 'vd-lavc-threads': '0',
      // Live TV: present frames on the audio clock and drop late ones
      // instead of stalling, so a slow moment doesn't snowball into stutter.
      'framedrop': 'vo',
      // After running dry, refill 3 s before resuming (mpv default is 1 s),
      // so a slow patch gives one short pause instead of constant stutter.
      'cache-pause-wait': '3',
      // Keep the stream cache in RAM; media_kit defaults to a disk cache,
      // which is slow on TV flash storage.
      'cache-on-disk': 'no',
      // media_kit picks OpenSL ES, which reports its latency badly on TVs,
      // leaving the sound out of step with the picture. AudioTrack reports
      // exact playback timestamps (what mpv-android uses).
      if (_android) 'ao': 'audiotrack,opensles',
    };
    for (final e in props.entries) {
      try {
        await np.setProperty(e.key, e.value);
      } catch (_) {}
    }
  }

  /// Opens [ch] from an already-built gateway URL.
  Future<void> open(Channel ch, String gatewayUrl) async {
    await ready;
    final np = player.platform;
    if (np is NativePlayer) {
      await np.setProperty('user-agent', ch.userAgent ?? kPlayerUserAgent);
      await np.setProperty('referrer', ch.referrer ?? '');
    }
    current = ch;
    await player.open(Media(gatewayUrl));
  }

  Future<void> stop() async {
    current = null;
    _resumeOnShow = false;
    await player.stop();
  }

  Future<void> dispose() {
    _all.remove(this);
    return player.dispose();
  }
}
