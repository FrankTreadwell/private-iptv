import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_controller.dart';
import '../core/gateway.dart';
import '../core/m3u.dart';
import '../core/stream_probe.dart';
import 'vod_player.dart';

/// The only protocols mpv may open (enforcement layer 4, see [PlayerScreen]).
const kMpvProtocolWhitelist = ['http', 'https', 'tcp', 'tls', 'crypto', 'httpproxy', 'data'];

/// Android: MediaCodec decodes into an AImageReader and mpv draws the frame
/// on the GPU without copying it (hwdec=mediacodec with vo=gpu). The
/// default, mediacodec-copy, copies every frame back to the CPU, which
/// stutters on TV chips at 1080p60.
///
/// Not vo=mediacodec_embed: it hands the decoder's raw buffer to Flutter's
/// texture, which ignores the buffer's crop. Decoders that pad a 720p frame
/// into a 1920x1088 buffer (Google TV Streamer) then show the picture in
/// one corner with the rest green. mpv applies the crop itself.
final videoConfiguration = Platform.isAndroid
    ? const VideoControllerConfiguration(vo: 'gpu', hwdec: 'mediacodec')
    : const VideoControllerConfiguration(enableHardwareAcceleration: true);

/// mpv properties for everything that plays through the gateway, live or not.
Map<String, String> baseMpvProps() {
  final gw = AppController.instance.gateway;
  return {
    'ytdl': 'no',
    if (gw != null) 'http-proxy': gw.proxyUrl,
    'network-timeout': '20',
    'cache': 'yes',
    'hls-bitrate': 'max',
    'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5',
    if (!Platform.isAndroid) 'vd-lavc-threads': '0',
    // Present frames on the audio clock and drop late ones instead of
    // stalling, so a slow moment doesn't snowball into stutter.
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
    if (Platform.isAndroid) 'ao': 'audiotrack,opensles',
  };
}

Future<void> applyMpvProps(Player player, Map<String, String> props) async {
  final np = player.platform;
  if (np is! NativePlayer) return;
  for (final e in props.entries) {
    try {
      await np.setProperty(e.key, e.value);
    } catch (_) {}
  }
}

/// True when mpv has nothing open: it gave the stream up.
Future<bool> isIdle(Player player) async {
  final np = player.platform;
  return np is NativePlayer && await np.getProperty('idle-active') == 'yes';
}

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
    _errSub = player.stream.error.listen((_) => _checkFailed());
  }

  static final bool _android = Platform.isAndroid;

  /// Every player not yet disposed (the guide preview, full-screen players).
  static final _all = <LivePlayer>{};

  /// Something to play once somebody is watching again.
  bool _resumeOnShow = false;

  /// Windows: the window is in the tray.
  static bool _inTray = false;

  /// Nobody is watching: a stream opened now (after a connection reset, say)
  /// waits until the app is back.
  static bool get hidden =>
      _inTray ||
      _android && const {AppLifecycleState.hidden, AppLifecycleState.paused}.contains(WidgetsBinding.instance.lifecycleState);

  /// Called once at startup.
  static void init() {
    AppController.instance
      ..stopStreams = _stopAllForReset
      ..isStreaming = (() => _all.any((p) => p.current != null && !p._resumeOnShow && p.failure.value == null) || VodPlayer.anyOpen);
    if (_android) AppLifecycleListener(onResume: _resumeDeferred);
  }

  /// The connections are about to be replaced: close every stream. The
  /// screens showing them open them again when the reset is over.
  static Future<void> _stopAllForReset() async {
    for (final p in _all.toList()) {
      p._opens++;
      p.failure.value = null;
      await p.player.stop();
    }
    await VodPlayer.stopAllForReset();
  }

  /// Windows: the window went to the tray. The app keeps running for sync,
  /// but nobody is watching, so stop streaming.
  static Future<void> stopAllForTray() async {
    _inTray = true;
    for (final p in _all.toList()) {
      if (p.current == null || !(p.player.state.playing || p.player.state.buffering)) continue;
      p._resumeOnShow = true;
      await p.player.stop(); // keeps [current] so it can come back
    }
    await VodPlayer.stopAllForTray();
  }

  /// The window is back: reopen what was playing, live (not a stale pause).
  static Future<void> resumeAfterTray() {
    _inTray = false;
    return _resumeDeferred();
  }

  static Future<void> _resumeDeferred() async {
    unawaited(VodPlayer.resumeDeferred());
    final app = AppController.instance;
    for (final p in _all.toList()) {
      final ch = p.current;
      if (!p._resumeOnShow || ch == null) continue;
      p._resumeOnShow = false;
      final gw = app.gateway;
      if (!app.vpnUp || app.resetting || gw == null) continue; // the player screens show "blocked"
      try {
        await p.open(ch);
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

  late final VideoController video = VideoController(player, configuration: videoConfiguration);

  /// The channel last opened (set before the stream starts).
  Channel? current;

  /// Completes once the mpv properties are set.
  late final Future<void> ready = _configure();

  /// True if [ch] is the open channel and it is playing or still loading.
  bool isOn(Channel ch) {
    final cur = current, app = AppController.instance;
    if (cur == null || failure.value != null || _loginRev != app.loginRev) return false;
    if (app.currentChannel(cur).url != app.currentChannel(ch).url) return false;
    return _resumeOnShow || player.state.playing || player.state.buffering;
  }

  int _loginRev = -1; // AppController.loginRev when the stream was opened
  String _gatewayUrl = '';

  Future<void> _configure() => applyMpvProps(player, {
        ...baseMpvProps(),
        'cache-secs': '20',
        'demuxer-readahead-secs': '10',
        'demuxer-max-bytes': _android ? '32MiB' : '64MiB',
        'demuxer-max-back-bytes': _android ? '4MiB' : '16MiB',
      });

  /// Why the open channel can't be played; null while it plays or loads.
  final failure = ValueNotifier<String?>(null);

  late final StreamSubscription<String> _errSub;
  int _opens = 0; // bumped by every open/stop, so late answers are dropped
  bool _checking = false;
  bool _disposed = false;

  /// mpv logged an error. Many are harmless, and media_kit's `playing` can't
  /// tell them apart: it turns true as soon as mpv *starts* opening a URL, and
  /// stays true when that fails. mpv going idle means it gave the stream up.
  Future<void> _checkFailed() async {
    final np = player.platform;
    if (np is! NativePlayer || _checking || current == null || failure.value != null) return;
    if (_resumeOnShow || AppController.instance.resetting) return; // stopped on purpose
    _checking = true;
    final opens = _opens;
    bool stale() => _disposed || opens != _opens;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 300)); // the error comes just before idle
      if (stale() || await np.getProperty('idle-active') != 'yes' || stale()) return;
      final why = await explainStreamFailure(_gatewayUrl);
      if (!stale()) failure.value = why;
    } catch (_) {
      if (!stale()) failure.value = "The stream couldn't be opened.";
    } finally {
      _checking = false;
      // Another channel was opened meanwhile; its error may have been skipped.
      if (!_disposed && opens != _opens) unawaited(_checkFailed());
    }
  }

  /// Opens [ch] through the gateway, with the URL it has in the loaded
  /// playlist ([ch] itself may be from before a login change). Throws if the
  /// link can't go through the gateway.
  Future<void> open(Channel ch) async {
    final app = AppController.instance;
    final gw = app.gateway;
    if (gw == null) throw StateError('VPN is not connected');
    final now = app.currentChannel(ch);
    final url = gw.stream(now.url);
    await ready;
    if (_disposed) return;
    _gatewayUrl = url;
    _loginRev = app.loginRev;
    _resumeOnShow = hidden;
    if (_resumeOnShow) {
      current = ch;
      return;
    }
    final np = player.platform;
    if (np is NativePlayer) {
      await np.setProperty('user-agent', now.userAgent ?? kPlayerUserAgent);
      await np.setProperty('referrer', now.referrer ?? '');
    }
    current = ch;
    _opens++;
    failure.value = null;
    await player.open(Media(url));
  }

  Future<void> stop() async {
    current = null;
    _opens++;
    failure.value = null;
    _resumeOnShow = false;
    await player.stop();
  }

  Future<void> dispose() {
    _all.remove(this);
    _disposed = true;
    _errSub.cancel();
    failure.dispose();
    return player.dispose();
  }
}
