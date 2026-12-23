import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_controller.dart';
import '../core/gateway.dart';
import '../core/m3u.dart';
import 'live_player.dart';

/// Small live picture of the selected channel at the top of the guide.
///
/// It plays on the guide's [LivePlayer], which the guide lends to the
/// full-screen player, so going full screen and coming back doesn't reload
/// the stream. Same VPN enforcement as [PlayerScreen]: only gateway URLs, the
/// gateway as http-proxy, and it stops as soon as the tunnel drops. It waits
/// until the selection settles before opening a stream, so scrolling through
/// channels doesn't open a connection per row. Removing this widget stops the
/// stream.
class GuidePreview extends StatefulWidget {
  const GuidePreview({super.key, required this.live, required this.channel, this.showVideo = true, this.onTap});
  final LivePlayer live;
  final Channel? channel;

  /// False while the full-screen player (which has the same player) is on top.
  final bool showVideo;
  final VoidCallback? onTap;

  @override
  State<GuidePreview> createState() => _GuidePreviewState();
}

class _GuidePreviewState extends State<GuidePreview> {
  static const _settle = Duration(milliseconds: 700);
  static const _vpnDown = 'VPN down — playback blocked';
  static const _resetting = 'Resetting the connection…';

  final app = AppController.instance;
  Timer? _debounce;
  late int _loginRev = app.loginRev;
  String? _status; // shown instead of the picture (VPN down, unplayable link…)

  LivePlayer get _live => widget.live;

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
    _schedule();
  }

  @override
  void didUpdateWidget(GuidePreview old) {
    super.didUpdateWidget(old);
    if (!widget.showVideo) return; // the full-screen player has the player now
    if (old.channel?.url != widget.channel?.url || !old.showVideo) {
      _status = null;
      _schedule();
    }
  }

  void _schedule() {
    _debounce?.cancel();
    final ch = widget.channel;
    if (ch != null && _live.isOn(ch)) return; // already playing (e.g. back from full screen)
    if (_live.current != null) _live.stop();
    _debounce = Timer(_settle, _open);
  }

  Future<void> _open() async {
    if (!mounted || !widget.showVideo) return;
    final ch = widget.channel;
    if (ch == null) return;
    String? why;
    if (app.resetting) {
      why = _resetting;
    } else if (!app.vpnUp || app.gateway == null) {
      why = _vpnDown;
    } else if (!Gateway.isRoutable(ch.url)) {
      why = "This channel's link can't be played";
    }
    setState(() => _status = why);
    if (why != null) {
      await _live.stop();
      return;
    }
    await _live.ready;
    if (!mounted || widget.channel != ch || !widget.showVideo) return;
    try {
      await _live.open(ch);
    } catch (_) {
      if (mounted) setState(() => _status = "Can't preview this channel");
    }
  }

  void _onApp() {
    // Covered: the full-screen player looks after the stream.
    if (!mounted || !widget.showVideo) return;
    if (app.resetting) {
      _debounce?.cancel();
      if (_status != _resetting) setState(() => _status = _resetting); // the reset stopped the stream
    } else if (!app.vpnUp) {
      _debounce?.cancel();
      _live.stop(); // kill switch, UI side
      if (_status == null || _status == _resetting) setState(() => _status = _vpnDown);
    } else if (_status == _vpnDown || _status == _resetting || _loginRev != app.loginRev) {
      _loginRev = app.loginRev;
      _schedule();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    app.removeListener(_onApp);
    _live.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = _live.player;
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
                if (widget.showVideo) Video(controller: _live.video, controls: NoVideoControls),
                ListenableBuilder(
                  listenable: _live.failure,
                  builder: (context, child) => StreamBuilder<bool>(
                    stream: player.stream.playing,
                    initialData: player.state.playing,
                    builder: (_, snap) {
                      final status = _status ?? _live.failure.value;
                      if (status != null) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(status, maxLines: 6, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: TextStyle(color: scheme.outline)),
                          ),
                        );
                      }
                      if (snap.data == true || widget.channel == null || !widget.showVideo) return const SizedBox.shrink();
                      return const Center(child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.5)));
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
