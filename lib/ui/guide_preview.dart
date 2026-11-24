import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_controller.dart';
import '../core/gateway.dart';
import '../core/m3u.dart';
import 'player_screen.dart' show kMpvProtocolWhitelist;

/// Small live picture of the selected channel at the top of the guide.
///
/// Same VPN enforcement as [PlayerScreen]: mpv only gets a gateway URL, its
/// http-proxy is the gateway, the protocol whitelist is shared, and it stops
/// as soon as the tunnel drops. It waits until the selection settles before
/// opening a stream, so scrolling through channels doesn't open a connection
/// per row. Callers must remove this widget (disposing the player) before
/// opening the full-screen player: providers often allow one stream at a time.
class GuidePreview extends StatefulWidget {
  const GuidePreview({super.key, required this.channel, this.onTap});
  final Channel? channel;
  final VoidCallback? onTap;

  @override
  State<GuidePreview> createState() => _GuidePreviewState();
}

class _GuidePreviewState extends State<GuidePreview> {
  static final bool _android = Platform.isAndroid;
  static const _settle = Duration(milliseconds: 700);

  final app = AppController.instance;
  late final Player _player = Player(
    configuration: PlayerConfiguration(
      protocolWhitelist: kMpvProtocolWhitelist,
      bufferSize: 4 * 1024 * 1024,
      logLevel: MPVLogLevel.error,
    ),
  );
  late final VideoController _video = VideoController(
    _player,
    configuration: _android
        ? const VideoControllerConfiguration(vo: 'mediacodec_embed', hwdec: 'mediacodec')
        : const VideoControllerConfiguration(enableHardwareAcceleration: true),
  );

  bool _ready = false;
  Timer? _debounce;
  String? _status; // shown instead of the picture (VPN down, unplayable link…)

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
    _init();
  }

  Future<void> _init() async {
    final np = _player.platform;
    if (np is NativePlayer) {
      final gw = app.gateway;
      final props = <String, String>{
        'ytdl': 'no',
        if (gw != null) 'http-proxy': gw.proxyUrl,
        'network-timeout': '15',
        'cache': 'yes',
        'cache-secs': '5',
        'cache-on-disk': 'no',
        'demuxer-max-bytes': '8MiB',
        'demuxer-max-back-bytes': '1MiB',
        // A thumbnail-sized picture: take the lightest HLS variant.
        'hls-bitrate': 'min',
        'framedrop': 'vo',
        if (_android) 'ao': 'audiotrack,opensles',
      };
      for (final e in props.entries) {
        try {
          await np.setProperty(e.key, e.value);
        } catch (_) {}
      }
    }
    if (!mounted) return;
    _ready = true;
    _schedule();
  }

  @override
  void didUpdateWidget(GuidePreview old) {
    super.didUpdateWidget(old);
    if (old.channel?.url != widget.channel?.url) _schedule();
  }

  void _schedule() {
    _debounce?.cancel();
    _player.stop();
    _debounce = Timer(_settle, _open);
  }

  Future<void> _open() async {
    if (!mounted || !_ready) return;
    final ch = widget.channel;
    if (ch == null) return;
    final gw = app.gateway;
    String? why;
    String? url;
    if (!app.vpnUp || gw == null) {
      why = 'VPN down — playback blocked';
    } else if (!Gateway.isRoutable(ch.url)) {
      why = "This channel's link can't be played";
    } else {
      try {
        url = gw.stream(ch.url);
      } catch (e) {
        why = "Can't preview this channel";
      }
    }
    setState(() => _status = why);
    if (url == null) {
      await _player.stop();
      return;
    }
    final np = _player.platform;
    if (np is NativePlayer) {
      await np.setProperty('user-agent', ch.userAgent ?? kPlayerUserAgent);
      await np.setProperty('referrer', ch.referrer ?? '');
    }
    if (!mounted || widget.channel != ch) return;
    await _player.open(Media(url));
  }

  void _onApp() {
    if (!mounted) return;
    if (!app.vpnUp) {
      _debounce?.cancel();
      _player.stop(); // kill switch, UI side
      if (_status == null) setState(() => _status = 'VPN down — playback blocked');
    } else if (_status == 'VPN down — playback blocked') {
      _schedule();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    app.removeListener(_onApp);
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeFocus(
      child: GestureDetector(
        onTap: widget.onTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Video(controller: _video, controls: NoVideoControls),
                StreamBuilder<bool>(
                  stream: _player.stream.playing,
                  initialData: _player.state.playing,
                  builder: (_, snap) {
                    if (_status != null) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(_status!, textAlign: TextAlign.center, style: TextStyle(color: scheme.outline)),
                        ),
                      );
                    }
                    if (snap.data == true || widget.channel == null) return const SizedBox.shrink();
                    return const Center(child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.5)));
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
