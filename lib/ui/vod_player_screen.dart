import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import '../core/epg.dart' show hhmm, redactUrl;
import '../core/stream_probe.dart' show resetMayHelp;
import '../core/vod.dart';
import '../core/vod_library.dart';
import '../core/watch_history.dart';
import 'lip_sync.dart';
import 'vod_player.dart';

/// Plays a movie or an episode through the VPN gateway (see PlayerScreen for
/// the enforcement layers). Left/Right skip, OK pauses, Down opens the audio
/// and subtitle choices. How far it got goes to [WatchHistory]; after an
/// episode comes the next one.
class VodPlayerScreen extends StatefulWidget {
  const VodPlayerScreen({super.key, required this.what});
  final VodPlayable what;

  @override
  State<VodPlayerScreen> createState() => _VodPlayerScreenState();
}

class _VodPlayerScreenState extends State<VodPlayerScreen> {
  final app = AppController.instance;
  final _vod = VodPlayer();
  Player get _player => _vod.player;
  final _focus = FocusNode();
  final _subs = <StreamSubscription<Object?>>[];

  late VodPlayable _what = widget.what;

  bool _blocked = false;
  bool _waiting = false; // for a connection reset
  String? _err;
  late int _loginRev = app.loginRev;
  final _provider = VodLibrary.instance.provider;

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
    _vod.failure.addListener(_onFailure);
    _vod.finished.addListener(_onFinished);
    _subs
      ..add(_player.stream.duration.listen((d) {
        if (d > Duration.zero) _duration = d; // 0 again once it's closed
      }))
      ..add(_player.stream.position.listen((_) {
        _note();
        _offerNext();
        if (mounted && _overlay) setState(() {});
      }))
      ..add(_player.stream.playing.listen((p) {
        if (p && mounted) _poke(); // restart the hide countdown
        if (!p) _note(settle: true);
      }))
      ..add(_player.stream.track.listen((t) => _showBitmapSubtitles(t.subtitle)));
    _poke();
    unawaited(_start());
  }

  Future<void> _start() async {
    await _vod.ready;
    await LipSync.apply(_player);
    await _play();
  }

  Future<void> _play() async {
    if (!mounted || app.resetting) return;
    if (!app.vpnUp || app.gateway == null) {
      await _vod.suspend();
      if (mounted) setState(() => _blocked = true);
      return;
    }
    setState(() {
      _blocked = false;
      _err = null;
    });
    try {
      await _vod.open(_what);
    } catch (e) {
      if (mounted) setState(() => _err = e is StateError ? e.message : '$e');
    }
  }

  void _onApp() {
    if (!mounted) return;
    if (app.resetting) {
      setState(() {
        _waiting = true;
        _blocked = false;
        _err = null;
      });
      return;
    }
    if (_waiting || _loginRev != app.loginRev) {
      _waiting = false;
      _loginRev = app.loginRev;
      if (VodLibrary.instance.provider != _provider) {
        unawaited(_vod.suspend());
        setState(() => _err = 'The playlist was changed. Go back and pick the title again.');
        return;
      }
      _play(); // continues where it was
      return;
    }
    if (!app.vpnUp && !_blocked) {
      unawaited(_vod.suspend()); // kill switch, UI side
      setState(() => _blocked = true);
    } else {
      setState(() {});
    }
  }

  void _onFailure() {
    if (!mounted) return;
    setState(() => _err = _vod.failure.value);
  }

  void _onFinished() {
    if (!_vod.finished.value || !mounted) return;
    _note(settle: true);
    // Also closes an open audio/subtitle dialog.
    final route = ModalRoute.of(context);
    Navigator.of(context).popUntil((r) => r == route || r.isFirst);
    if (_what.nextEpisode == null || _nextDeclined) {
      Navigator.of(context).pop();
    } else if (_unattended >= _maxUnattended) {
      setState(() {
        _stillThere = true;
        _nextOffered = false;
      });
    } else {
      _unattended++;
      _playNext();
    }
  }

  // ---- How far it was watched ----

  Duration _duration = Duration.zero; // of what is open now
  late WatchRecorder? _recorder = _recorderOf(_what);

  static WatchRecorder? _recorderOf(VodPlayable w) =>
      w.item == null ? null : WatchHistory.instance.recorder(w.item!, episode: w.episode);

  void _note({bool settle = false}) => _recorder?.update(_vod.position, _duration, next: _what.nextEpisode, settle: settle);

  // ---- The next episode ----

  /// Episodes that started by themselves since somebody last pressed
  /// something. After a few it asks, instead of playing to an empty room.
  int _unattended = 0;
  static const _maxUnattended = 3;
  bool _stillThere = false;

  /// The offer near the end, and whether Back was pressed on it.
  bool _nextOffered = false, _nextDeclined = false;
  static const _offerAt = Duration(seconds: 30);

  void _offerNext() {
    final left = _duration - _vod.position;
    final offer = _duration > _offerAt * 4 && left <= _offerAt && !_nextDeclined && _what.nextEpisode != null;
    if (offer != _nextOffered && mounted) setState(() => _nextOffered = offer);
  }

  void _playNext() {
    final e = _what.nextEpisode;
    if (e == null || !mounted) return;
    _note(settle: true);
    final had = WatchHistory.instance.episode(_what.item!, e.season, e.number);
    _seekTimer?.cancel();
    setState(() {
      _what = _what.next(start: had != null && had.started ? had.position : null)!;
      _recorder = _recorderOf(_what);
      _duration = Duration.zero;
      _seekTo = null;
      _nextOffered = _nextDeclined = _stillThere = false;
    });
    _poke();
    _play();
  }

  void _touched() => _unattended = 0;

  /// Picture-based subtitles (Blu-ray, DVD, broadcast) can't be drawn as text
  /// by media_kit; mpv draws those itself.
  void _showBitmapSubtitles(SubtitleTrack t) {
    final np = _player.platform;
    if (np is! NativePlayer) return;
    final bitmap = RegExp('pgs|dvd|dvb|xsub|vobsub').hasMatch(t.codec ?? '');
    np.setProperty('sub-visibility', bitmap ? 'yes' : 'no').catchError((_) {});
  }

  // ---- Skipping: presses add up, then one seek ----

  Duration? _seekTo;
  Timer? _seekTimer;

  void _skip(Duration by) {
    if (_blocked || _waiting || _stillThere || _err != null || _player.state.duration <= Duration.zero) return;
    final end = _player.state.duration;
    var to = (_seekTo ?? _vod.position) + by;
    if (to < Duration.zero) to = Duration.zero;
    if (to > end) to = end;
    setState(() => _seekTo = to);
    _seekTimer?.cancel();
    _seekTimer = Timer(const Duration(milliseconds: 400), _commitSeek);
    _poke();
  }

  Future<void> _commitSeek() async {
    _seekTimer?.cancel();
    final to = _seekTo;
    if (to == null) return;
    await _vod.seek(to);
    if (mounted && _seekTo == to) setState(() => _seekTo = null);
  }

  // ---- Overlay ----

  bool _overlay = true;
  bool _menu = false;
  Timer? _hideTimer;

  void _poke() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && !_blocked && _err == null && _seekTo == null && _player.state.playing) setState(() => _overlay = false);
    });
    if (!_overlay) setState(() => _overlay = true);
  }

  void _hideOverlay() {
    _hideTimer?.cancel();
    if (_overlay) setState(() => _overlay = false);
  }

  void _playPause() {
    _touched();
    if (_stillThere) return _playNext();
    _player.playOrPause();
    _poke();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    _touched();
    // Back belongs to PopScope (see PlayerScreen).
    if (k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.browserBack) return KeyEventResult.ignored;
    final held = e is KeyRepeatEvent;
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) {
      _skip(Duration(seconds: held ? -30 : -10));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.mediaFastForward) {
      _skip(Duration(seconds: held ? 30 : 10));
      return KeyEventResult.handled;
    }
    if (held) return KeyEventResult.handled;
    if (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter) {
      if (_canReset) {
        _reset();
      } else if (_err != null || _blocked) {
        _play();
      } else if (_nextOffered) {
        _playNext();
      } else {
        _playPause();
      }
    } else if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.mediaPlayPause) {
      _playPause();
    } else if (k == LogicalKeyboardKey.mediaTrackNext || k == LogicalKeyboardKey.keyN) {
      _playNext();
    } else if (k == LogicalKeyboardKey.mediaPlay) {
      _player.play();
    } else if (k == LogicalKeyboardKey.mediaPause) {
      _player.pause();
      _poke();
    } else if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.contextMenu) {
      _openMenu();
    } else if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.info) {
      _poke();
    } else if (k == LogicalKeyboardKey.escape && !Platform.isAndroid) {
      Navigator.of(context).pop();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  bool get _canReset => !_blocked && _err != null && resetMayHelp(_err!);

  /// Another VPN server; [_onApp] then opens the title again.
  void _reset() {
    if (!app.busy) app.resetConnections(reloadChannels: false);
  }

  Future<void> _openMenu() async {
    if (_menu) return;
    _menu = true;
    _poke();
    await showDialog<void>(context: context, builder: (_) => _TrackMenu(vod: _vod, next: _what.nextEpisode, onNext: _playNext));
    _menu = false;
    if (mounted) {
      _focus.requestFocus();
      _poke();
    }
  }

  @override
  void dispose() {
    // Not right here: the screens below can't be told while this one goes away.
    final recorder = _recorder, at = _vod.position, duration = _duration, next = _what.nextEpisode;
    scheduleMicrotask(() => recorder?.update(at, duration, next: next, settle: true));
    app.removeListener(_onApp);
    _hideTimer?.cancel();
    _seekTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _focus.dispose();
    _vod.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final show = _overlay || _blocked || _stillThere || _err != null;
    return PopScope(
      // TV: Back first hides the overlay, the next Back leaves.
      // While the next episode is offered, Back turns that down.
      canPop: !_nextOffered && !(Device.isTv && _overlay && !_blocked && !_stillThere && _err == null && _player.state.playing),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_nextOffered) {
          setState(() {
            _nextOffered = false;
            _nextDeclined = true;
          });
        } else {
          _hideOverlay();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: true,
          focusNode: _focus,
          onKeyEvent: _onKey,
          child: MouseRegion(
            cursor: show ? SystemMouseCursors.basic : SystemMouseCursors.none,
            onHover: (_) {
              _touched();
              _poke();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                _touched();
                _overlay ? _hideOverlay() : _poke();
              },
              onDoubleTap: _playPause,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (!_blocked) Video(controller: _vod.video, controls: NoVideoControls),
                  if (!_blocked && _err == null)
                    StreamBuilder<bool>(
                      stream: _player.stream.buffering,
                      initialData: _player.state.buffering,
                      builder: (_, s) =>
                          s.data == true || _waiting ? const Center(child: CircularProgressIndicator(color: Colors.white70)) : const SizedBox.shrink(),
                    ),
                  IgnorePointer(
                    ignoring: !show,
                    child: AnimatedOpacity(
                      opacity: show ? 1 : 0,
                      duration: const Duration(milliseconds: 250),
                      // The remote's keys are handled above; focus stays on the video.
                      child: ExcludeFocus(child: Column(children: [_topBar(), const Spacer(), if (!_blocked && !_stillThere && _err == null) _bottomBar()])),
                    ),
                  ),
                  if (_nextOffered && !_blocked && _err == null) _nextCard(),
                  if (_waiting) Align(alignment: const Alignment(0, 0.25), child: Text(app.busyText ?? 'Resetting the connection…', style: _dim)),
                  if (_blocked)
                    _message(Icons.vpn_lock, 'VPN is ${app.vpn.state} — playback blocked', app.vpnUp ? 'Resume' : null)
                  else if (_err != null)
                    _message(Icons.error_outline, redactUrl(_err!), 'Try again')
                  else if (_stillThere)
                    _message(Icons.live_help_outlined, 'Still watching?', 'Play ${_what.nextEpisode?.code ?? 'the next episode'}', onPressed: _playNext),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const _dim = TextStyle(color: Colors.white70, fontSize: 15);
  static const _shade = [Color(0xCC000000), Color(0x00000000)];

  /// OK or a click on it doesn't wait for the end.
  Widget _nextCard() {
    final e = _what.nextEpisode;
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ExcludeFocus(
          child: FilledButton.icon(
            onPressed: () {
              _touched();
              _playNext();
            },
            icon: const Icon(Icons.skip_next),
            label: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: Text('${Device.isTv ? 'Press OK for ' : 'Next: '}${e?.code ?? ''}\n${e?.title ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _message(IconData icon, String text, String? action, {VoidCallback? onPressed}) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: onPressed == null ? Colors.redAccent : Colors.white70, size: 56),
              const SizedBox(height: 12),
              Text(text, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 18)),
              const SizedBox(height: 16),
              if (_canReset) ...[
                ExcludeFocus(
                  child: FilledButton.icon(
                    onPressed: app.busy ? null : _reset,
                    icon: const Icon(Icons.restart_alt),
                    label: Text(Device.isTv ? 'Press OK to reset the connection' : 'Reset connection and try again'),
                  ),
                ),
                if (!Device.isTv) ...[const SizedBox(height: 8), ExcludeFocus(child: TextButton(onPressed: _play, child: const Text('Try again')))],
              ] else if (action != null)
                ExcludeFocus(child: FilledButton(onPressed: onPressed ?? _play, child: Text(Device.isTv ? 'Press OK: $action' : action)))
              else
                const Text('Waiting for the tunnel…', style: _dim),
            ],
          ),
        ),
      );

  Widget _topBar() => DecoratedBox(
        decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: _shade)),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 16, 24),
            child: Row(
              children: [
                IconButton(color: Colors.white, tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).pop()),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_what.title,
                          style: const TextStyle(color: Colors.white, fontSize: 18), maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (_what.subtitle.isNotEmpty) Text(_what.subtitle, style: _dim, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _bottomBar() {
    final total = _player.state.duration;
    final at = _seekTo ?? _vod.position;
    final left = total - at;
    final ms = total.inMilliseconds.toDouble();
    return DecoratedBox(
      decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: _shade)),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 32, 16, 12),
          child: Column(
            children: [
              if (total > Duration.zero) ...[
                Row(
                  children: [
                    Text(clock(at), style: _dim),
                    Expanded(
                      child: Slider(
                        max: ms,
                        value: at.inMilliseconds.toDouble().clamp(0, ms),
                        onChanged: (v) {
                          _seekTimer?.cancel();
                          setState(() => _seekTo = Duration(milliseconds: v.round()));
                          _poke();
                        },
                        onChangeEnd: (_) => _commitSeek(),
                      ),
                    ),
                    Text(clock(total), style: _dim),
                  ],
                ),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _button(Icons.replay_10, 'Back 10 seconds', () => _skip(const Duration(seconds: -10))),
                  StreamBuilder<bool>(
                    stream: _player.stream.playing,
                    initialData: _player.state.playing,
                    builder: (_, s) => _button(s.data == true ? Icons.pause : Icons.play_arrow, s.data == true ? 'Pause' : 'Play', _playPause, size: 40),
                  ),
                  _button(Icons.forward_10, 'Forward 10 seconds', () => _skip(const Duration(seconds: 10))),
                  if (_what.nextEpisode != null) _button(Icons.skip_next, 'Next episode', _playNext),
                  const SizedBox(width: 16),
                  _button(Icons.subtitles_outlined, 'Audio and subtitles', _openMenu),
                ],
              ),
              Text(
                [
                  if (total > Duration.zero) 'Ends at ${hhmm(DateTime.now().add(left))}',
                  if (Device.isTv) 'Left/Right skip · OK pause · Down audio, subtitles${_what.nextEpisode == null ? '' : ' and next episode'}',
                ].join('   '),
                style: _dim,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _button(IconData icon, String tip, VoidCallback onPressed, {double size = 28}) =>
      IconButton(color: Colors.white, iconSize: size, tooltip: tip, icon: Icon(icon), onPressed: onPressed);
}

/// Audio track, subtitles and sound delay. A plain list, so a remote works.
class _TrackMenu extends StatefulWidget {
  const _TrackMenu({required this.vod, required this.next, required this.onNext});
  final VodPlayer vod;
  final VodEpisode? next;
  final VoidCallback onNext;

  @override
  State<_TrackMenu> createState() => _TrackMenuState();
}

class _TrackMenuState extends State<_TrackMenu> {
  Player get p => widget.vod.player;

  static String _label(int n, String? title, String? language, String? codec) {
    final parts = [
      if (language != null && language.isNotEmpty) language.toUpperCase(),
      if (title != null && title.isNotEmpty) title,
    ];
    return '${parts.isEmpty ? 'Track $n' : parts.join(' · ')}${codec == null || codec.isEmpty ? '' : '  ($codec)'}';
  }

  Widget _row(String text, bool on, VoidCallback onTap, {bool autofocus = false}) => ListTile(
        dense: true,
        autofocus: autofocus,
        leading: Icon(on ? Icons.radio_button_checked : Icons.radio_button_off),
        title: Text(text),
        onTap: onTap,
      );

  @override
  Widget build(BuildContext context) => StreamBuilder<Object>(
        stream: p.stream.track,
        builder: (context, _) {
          final head = Theme.of(context).textTheme.titleSmall;
          bool real(String id) => id != 'auto' && id != 'no';
          final audio = p.state.tracks.audio.where((t) => real(t.id)).toList();
          final subs = p.state.tracks.subtitle.where((t) => real(t.id)).toList();
          final now = p.state.track;
          return AlertDialog(
            title: const Text('Audio and subtitles'),
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
            content: SizedBox(
              width: 420,
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (widget.next case final e?)
                    ListTile(
                      dense: true,
                      autofocus: true,
                      leading: const Icon(Icons.skip_next),
                      title: Text('Next episode: ${e.code} · ${e.title}', maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () {
                        Navigator.pop(context);
                        widget.onNext();
                      },
                    ),
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Audio', style: head)),
                  if (audio.isEmpty) const ListTile(dense: true, title: Text('No audio tracks yet')),
                  for (final (i, t) in audio.indexed)
                    _row(
                      _label(i + 1, t.title, t.language, t.codec),
                      // "auto" is mpv's own pick: usually the first track.
                      now.audio.id == t.id || now.audio.id == 'auto' && (t.isDefault ?? false),
                      () => widget.vod.chooseAudio(t),
                      autofocus: i == 0 && widget.next == null,
                    ),
                  const SizedBox(height: 8),
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('Subtitles', style: head)),
                  _row('Off', !real(now.subtitle.id), () => widget.vod.chooseSubtitle(SubtitleTrack.no()), autofocus: audio.isEmpty && widget.next == null),
                  if (subs.isEmpty && audio.isNotEmpty)
                    const ListTile(
                      dense: true,
                      title: Text("This copy has no subtitles to turn on. Any text you see is part of the picture and can't be turned off."),
                    ),
                  for (final (i, t) in subs.indexed)
                    _row(_label(i + 1, t.title, t.language, t.codec), now.subtitle.id == t.id, () => widget.vod.chooseSubtitle(t)),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text('Sound delay: ${LipSync.label ?? 'none'}', style: head),
                  ),
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.remove),
                    title: const Text('Sound earlier'),
                    onTap: () => setState(() => LipSync.nudge(p, -0.05)),
                  ),
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.add),
                    title: const Text('Sound later'),
                    onTap: () => setState(() => LipSync.nudge(p, 0.05)),
                  ),
                ],
              ),
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
          );
        },
      );
}
