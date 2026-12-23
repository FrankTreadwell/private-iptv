import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import '../core/epg.dart';
import '../core/m3u.dart';
import 'favorite_button.dart';
import 'live_player.dart';

/// Plays channels strictly through the local VPN gateway.
///
/// Enforcement layers:
///  1. The only URL mpv ever receives is a 127.0.0.1 gateway URL.
///  2. HLS playlists are rewritten by the gateway so every segment/key URI
///     also points at the gateway.
///  3. mpv's http-proxy is the gateway (authenticated), so any URL that slips
///     past rewriting (e.g. DASH absolute BaseURL) still goes through the tunnel.
///  4. The FFmpeg protocol whitelist excludes udp/rtp/rtmp/rtsp/etc.
///  5. The gateway only dials through the WireGuard netstack and returns 503
///     while the tunnel is unhealthy; this screen also stops playback.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, required this.channels, required this.startIndex, this.live});
  final List<Channel> channels;
  final int startIndex;

  /// A player that may already be playing the channel (the guide's preview).
  /// It's borrowed: playback carries on without reloading, and this screen
  /// leaves it running when it closes. Without one, the screen makes its own.
  final LivePlayer? live;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final app = AppController.instance;
  late final LivePlayer _live = widget.live ?? LivePlayer();
  bool get _ownsPlayer => widget.live == null;
  static final bool _android = Platform.isAndroid;
  Player get _player => _live.player;
  VideoController get _video => _live.video;
  late int _index = widget.startIndex;
  bool _blocked = false;
  String? _err;
  bool _ready = false;
  final _focus = FocusNode();

  Channel get _ch => widget.channels[_index];

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
    _live.failure.addListener(_onFailure);
    _err = _live.failure.value;
    // Restart the hide countdown (loading can take longer than it).
    _playingSub = _player.stream.playing.listen((p) {
      if (!p || !mounted) return;
      _poke();
    });
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _overlay) setState(() {});
    });
    _poke();
    _init();
    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) => _readStats());
  }

  // ---- Lip sync: a per-device audio delay, kept across channels and restarts ----
  // (TVs and soundbars add their own audio processing delay that the player
  // can't see.)

  static double? _audioDelay;
  static File get _delayFile => Platform.isWindows
      ? File('${Platform.environment['APPDATA']}\\PrivateIPTV\\audio_delay.txt')
      : File('${Directory.systemTemp.parent.path}/audio_delay.txt'); // app's private data dir

  Future<void> _applyAudioDelay() async {
    if (_audioDelay == null) {
      try {
        _audioDelay = double.tryParse((await _delayFile.readAsString()).trim()) ?? 0;
      } catch (_) {
        _audioDelay = 0;
      }
    }
    final np = _player.platform;
    if (np is NativePlayer) await np.setProperty('audio-delay', _audioDelay!.toStringAsFixed(2));
  }

  void _nudgeAudio(double d) {
    _audioDelay = (((_audioDelay ?? 0) + d) * 100).roundToDouble() / 100;
    _applyAudioDelay();
    try {
      _delayFile.writeAsStringSync(_audioDelay!.toStringAsFixed(2));
    } catch (_) {}
    setState(() {});
  }

  String get _delayLabel {
    final d = _audioDelay ?? 0;
    if (d == 0) return 'Sound out of sync? Left/Right to adjust';
    return 'Sound ${(d.abs() * 1000).round()} ms ${d < 0 ? 'earlier' : 'later'} · Left/Right to adjust';
  }

  // ---- Stream health: buffer length, download speed, stalls ----

  Timer? _statsTimer;
  String _stats = '';
  int _stalls = 0;
  bool _wasStalled = false;
  int _statsTick = 0;

  Future<void> _readStats() async {
    final np = _player.platform;
    if (np is! NativePlayer || !mounted) return;
    try {
      final cache = double.tryParse(await np.getProperty('demuxer-cache-duration')) ?? 0;
      final speed = double.tryParse(await np.getProperty('cache-speed')) ?? 0; // bytes/s
      final stalled = await np.getProperty('paused-for-cache') == 'yes';
      final drops = await np.getProperty('frame-drop-count');
      final avsync = double.tryParse(await np.getProperty('avsync')) ?? 0;
      if (stalled && !_wasStalled) _stalls++;
      _wasStalled = stalled;
      final s = 'Buffer ${cache.toStringAsFixed(0)}s · ${(speed * 8 / 1e6).toStringAsFixed(1)} Mbit/s'
          '${_stalls > 0 ? ' · $_stalls stall${_stalls == 1 ? '' : 's'}' : ''}';
      // Logged for diagnosing TV stutter (adb logcat -s flutter).
      if (++_statsTick % 3 == 0 || stalled) {
        debugPrint('[stream] ${_ch.name}: cache=${cache.toStringAsFixed(1)}s '
            'speed=${(speed / 1024).toStringAsFixed(0)}KiB/s stalled=$stalled stalls=$_stalls drops=$drops '
            'avsync=${(avsync * 1000).toStringAsFixed(0)}ms ao=${await np.getProperty('current-ao')}');
      }
      if (s != _stats && mounted) {
        _stats = s;
        if (_overlay) setState(() {}); // no rebuilds while the picture is unobstructed
      }
    } catch (_) {}
  }

  StreamSubscription<bool>? _playingSub;

  /// The stream couldn't be opened (or a new one is being tried: null).
  void _onFailure() {
    if (mounted) setState(() => _err = _live.failure.value);
  }

  Future<void> _init() async {
    await _live.ready; // mpv properties (gateway proxy, caches…), see LivePlayer
    await _applyAudioDelay();
    _ready = true;
    // Handed over from the guide's preview already playing this channel:
    // carry on instead of reloading.
    if (app.vpnUp && _live.isOn(_ch)) return;
    await _play();
  }

  /// The connections are being reset; the channel comes back afterwards.
  bool _waiting = false;
  late int _loginRev = app.loginRev;

  void _onApp() {
    if (!mounted) return;
    if (app.resetting) {
      // The streams were stopped by the reset.
      setState(() {
        _waiting = true;
        _blocked = false;
        _err = null;
      });
      return;
    }
    if (_waiting || _loginRev != app.loginRev) {
      // Reset done, or the channels now come from another login. Without a
      // tunnel this shows "blocked", and the next successful reset resumes.
      _waiting = false;
      _loginRev = app.loginRev;
      _play();
      return;
    }
    if (!app.vpnUp && !_blocked) {
      _player.stop(); // kill switch, UI side
      setState(() => _blocked = true);
    } else {
      setState(() {});
    }
  }

  Future<void> _play() async {
    if (!_ready || app.resetting) return;
    if (!app.vpnUp || app.gateway == null) {
      await _player.stop();
      if (!mounted) return;
      setState(() => _blocked = true);
      return;
    }
    setState(() {
      _blocked = false;
      _err = null;
    });
    try {
      await _live.open(_ch);
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  void _step(int d) {
    _stalls = 0;
    _wasStalled = false;
    final n = widget.channels.length;
    _index = (_index + d) % n;
    if (_index < 0) _index += n;
    _poke(); // show the new channel's info
    _play();
  }

  // ---- Overlay (title bar + guide panel): visible briefly, then fades out ----

  bool _overlay = true;
  Timer? _hideTimer;
  Timer? _clock; // keeps the programme progress current while visible
  static const _overlayFor = Duration(seconds: 5);

  /// Show the overlay and (re)start the hide countdown.
  void _poke() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_overlayFor, () {
      // Stay up while something needs attention.
      if (mounted && !_blocked && _err == null && _player.state.playing) setState(() => _overlay = false);
    });
    if (!_overlay) setState(() => _overlay = true);
  }

  void _hideOverlay() {
    _hideTimer?.cancel();
    if (_overlay) setState(() => _overlay = false);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    // Back is handled by PopScope (system back); it must not re-show the
    // overlay first, or the "Back hides the overlay" step repeats forever.
    if (k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.browserBack) return KeyEventResult.ignored;
    final wasHidden = !_overlay;
    _poke(); // any other key brings the info back
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.channelUp || k == LogicalKeyboardKey.pageUp) {
      _step(-1);
    } else if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.pageDown) {
      _step(1);
    } else if (k == LogicalKeyboardKey.escape && !_android) {
      // Desktop only. On Android, Back arrives as a system back (PopScope);
      // handling the key here too would pop two screens.
      Navigator.of(context).pop();
    } else if (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter) {
      if (_err != null) {
        app.resetConnections(); // see _failed
      } else if (!wasHidden) {
        _player.playOrPause(); // OK: first press just shows the info
      }
    } else if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.mediaPlayPause) {
      _player.playOrPause();
    } else if (k == LogicalKeyboardKey.keyF || k == LogicalKeyboardKey.colorF2Yellow) {
      app.toggleFavorite(_ch);
    } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
      // Lip sync: Left = sound earlier, Right = sound later (first press only shows the info).
      if (!wasHidden) _nudgeAudio(k == LogicalKeyboardKey.arrowLeft ? -0.05 : 0.05);
    } else if (k == LogicalKeyboardKey.info) {
      // just show the overlay
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    app.removeListener(_onApp);
    _live.failure.removeListener(_onFailure);
    _playingSub?.cancel();
    _hideTimer?.cancel();
    _clock?.cancel();
    _statsTimer?.cancel();
    _focus.dispose();
    if (_ownsPlayer) _live.dispose(); // a borrowed player keeps playing in the guide
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final show = _overlay || _blocked || _err != null;
    return PopScope(
      // TV: Back first hides the info overlay, the next Back leaves.
      canPop: !(Device.isTv && _overlay && !_blocked && _err == null),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _hideOverlay();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: true,
          focusNode: _focus,
          onKeyEvent: _onKey,
          child: MouseRegion(
            cursor: show ? SystemMouseCursors.basic : SystemMouseCursors.none,
            onHover: (_) => _poke(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // Tap: toggle the overlay (touch screens / mouse).
              onTap: () => _overlay ? _hideOverlay() : _poke(),
              onDoubleTap: () => _player.playOrPause(),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // No built-in controls: a seek bar is meaningless for live TV,
                  // and our overlay covers channel switching and play/pause.
                  if (!_blocked) Video(controller: _video, controls: NoVideoControls),
                  if (_blocked) _blockedOverlay(),
                  if (!_blocked && _err == null)
                    StreamBuilder<bool>(
                      stream: _player.stream.buffering,
                      initialData: _player.state.buffering,
                      builder: (context, s) => s.data == true ? const Center(child: CircularProgressIndicator(color: Colors.white70)) : const SizedBox.shrink(),
                    ),
                  _fade(show, Align(alignment: Alignment.topCenter, child: _topBar())),
                  _fade(show, Align(alignment: Alignment.bottomCenter, child: _guidePanel())),
                  if (_waiting)
                    Align(
                      alignment: const Alignment(0, 0.25),
                      child: Text(app.busyText ?? 'Resetting the connection…', style: const TextStyle(color: Colors.white70, fontSize: 16)),
                    ),
                  if (_err != null && !_blocked) _failed(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fade(bool show, Widget child) => IgnorePointer(
        ignoring: !show,
        child: AnimatedOpacity(opacity: show ? 1 : 0, duration: const Duration(milliseconds: 250), child: child),
      );

  static const _shade = [Color(0xCC000000), Color(0x00000000)];

  Widget _topBar() => DecoratedBox(
        decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: _shade)),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 24),
            child: Row(
              children: [
                IconButton(color: Colors.white, icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).pop()),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${_ch.name}   ${_index + 1}/${widget.channels.length}',
                          style: const TextStyle(color: Colors.white, fontSize: 18), overflow: TextOverflow.ellipsis),
                      if (_stats.isNotEmpty) Text(_stats, style: const TextStyle(color: Colors.white60, fontSize: 13)),
                      Text(_delayLabel, style: const TextStyle(color: Colors.white60, fontSize: 13)),
                    ],
                  ),
                ),
                StreamBuilder<bool>(
                  stream: _player.stream.playing,
                  initialData: _player.state.playing,
                  builder: (context, s) => IconButton(
                    color: Colors.white,
                    tooltip: s.data == true ? 'Pause' : 'Play',
                    icon: Icon(s.data == true ? Icons.pause : Icons.play_arrow),
                    onPressed: () {
                      _player.playOrPause();
                      _poke();
                    },
                  ),
                ),
                FavoriteButton(key: ValueKey(_ch.favKey), channel: _ch, color: Colors.white),
                IconButton(color: Colors.white, tooltip: 'Previous channel', icon: const Icon(Icons.keyboard_arrow_up), onPressed: () => _step(-1)),
                IconButton(color: Colors.white, tooltip: 'Next channel', icon: const Icon(Icons.keyboard_arrow_down), onPressed: () => _step(1)),
              ],
            ),
          ),
        ),
      );

  /// Guide info for the current channel: what's on now (time, progress,
  /// description) and what's next. Nothing when the guide has no data.
  Widget _guidePanel() {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final (cur, next) = app.epg?.nowNext(_ch, now) ?? (null, null);
    if (cur == null && next == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final progress = cur == null ? null : ((now - cur.start) / (cur.stop - cur.start)).clamp(0.0, 1.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [_shade[0], _shade[0], _shade[1]], stops: const [0, 0.6, 1]),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 48, 32, 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1100),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (cur != null) ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Flexible(
                        child:
                            Text(cur.title, style: theme.textTheme.headlineSmall?.copyWith(color: Colors.white), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      const SizedBox(width: 16),
                      Text(timeRange(cur), style: const TextStyle(color: Colors.white70, fontSize: 16)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(value: progress, minHeight: 4, backgroundColor: Colors.white24),
                  ),
                  if (cur.desc.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(cur.desc, style: const TextStyle(color: Colors.white70, fontSize: 15), maxLines: 2, overflow: TextOverflow.ellipsis),
                  ],
                ],
                if (next != null) ...[
                  SizedBox(height: cur != null ? 10 : 0),
                  Text('Next  ${hhmm(next.startTime)}   ${next.title}',
                      style: const TextStyle(color: Colors.white60, fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Why the channel doesn't play, and a way out: fresh connections often
  /// help (an old session still counted, a refused VPN server). The remote's
  /// OK does the same as the button.
  Widget _failed() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(redactUrl(_err!), textAlign: TextAlign.center, style: const TextStyle(color: Colors.redAccent, fontSize: 16)),
              const SizedBox(height: 16),
              ExcludeFocus(
                child: FilledButton.icon(
                  onPressed: app.busy ? null : app.resetConnections,
                  icon: const Icon(Icons.restart_alt),
                  label: Text(Device.isTv ? 'Press OK to reset the connection' : 'Reset connection and try again'),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _blockedOverlay() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.vpn_lock, color: Colors.redAccent, size: 56),
          const SizedBox(height: 12),
          Text('VPN is ${app.vpn.state} — playback blocked', style: const TextStyle(color: Colors.white, fontSize: 18)),
          if (app.vpn.error != null) Text(app.vpn.error!, style: const TextStyle(color: Colors.white70)),
          const SizedBox(height: 16),
          FilledButton(onPressed: app.vpnUp ? _play : null, child: Text(app.vpnUp ? 'Resume' : 'Waiting for tunnel…')),
        ],
      ),
    );
  }
}
