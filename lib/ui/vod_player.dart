import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_controller.dart';
import '../core/gateway.dart';
import '../core/stream_probe.dart';
import '../core/vod.dart';
import '../core/xtream.dart';
import 'live_player.dart';
import 'track_choice.dart';

/// One mpv instance for a movie or an episode. Same enforcement as
/// [LivePlayer] (protocol whitelist, gateway as http-proxy, gateway URLs
/// only), but it can seek, and it comes back to the same position after the
/// stream had to be closed.
class VodPlayer {
  VodPlayer() {
    _all.add(this);
    _subs = [
      player.stream.error.listen((_) => _checkFailed()),
      player.stream.position.listen(_onPosition),
      player.stream.completed.listen((done) {
        if (done) _onCompleted();
      }),
      player.stream.tracks.listen(_onTracks),
    ];
  }

  static final _all = <VodPlayer>{};

  static bool get anyOpen => _all.any((p) => p._open != null);

  /// The connections are about to be replaced; the screen reopens the title.
  static Future<void> stopAllForReset() async {
    for (final p in _all.toList()) {
      await p.suspend();
    }
  }

  /// Windows: the window went to the tray. Close the stream instead of
  /// pausing it: a paused one still counts against the account's connections.
  static Future<void> stopAllForTray() async {
    for (final p in _all.toList()) {
      if (p._open == null) continue;
      p._resumeOnShow = true;
      p._wasPlaying = p.player.state.playing;
      await p.suspend();
    }
  }

  static Future<void> resumeDeferred() async {
    final app = AppController.instance;
    for (final p in _all.toList()) {
      final what = p._last;
      if (!p._resumeOnShow || what == null) continue;
      p._resumeOnShow = false;
      if (!app.vpnUp || app.resetting) continue; // the screen shows "blocked"
      try {
        await p.open(what, play: p._wasPlaying);
      } catch (_) {}
    }
  }

  final Player player = Player(
    configuration: PlayerConfiguration(
      protocolWhitelist: kMpvProtocolWhitelist,
      bufferSize: (Platform.isAndroid ? 32 : 128) * 1024 * 1024,
      logLevel: MPVLogLevel.error,
    ),
  );

  late final VideoController video = VideoController(player, configuration: videoConfiguration);

  late final Future<void> ready = applyMpvProps(player, {
    ...baseMpvProps(),
    'cache-secs': '60',
    'demuxer-readahead-secs': '30',
    'demuxer-max-bytes': Platform.isAndroid ? '32MiB' : '128MiB',
    'demuxer-max-back-bytes': Platform.isAndroid ? '8MiB' : '64MiB',
  });

  VodPlayable? _open; // null while closed
  VodPlayable? _last;
  bool _resumeOnShow = false;
  bool _wasPlaying = true; // before the window went to the tray
  bool _disposed = false;
  bool _checking = false;
  int _opens = 0;
  String _gatewayUrl = '';
  late final List<StreamSubscription<Object?>> _subs;

  /// Where playback is; kept when the stream is closed, so [open] can return.
  Duration get position => _position;
  Duration _position = Duration.zero;

  /// Why the title can't be played; null while it plays or loads.
  final failure = ValueNotifier<String?>(null);

  /// True once the title has played to its end.
  final finished = ValueNotifier<bool>(false);

  /// Until a freshly opened file reaches its start position, mpv reports 0.
  Duration? _startingAt;

  void _onPosition(Duration p) {
    if (_open == null || p <= Duration.zero) return;
    if (_startingAt case final s?) {
      if (p < s - const Duration(seconds: 30)) return;
      _startingAt = null;
    }
    _position = p;
  }

  bool _pickAudio = false, _pickSubtitles = false;
  AudioTrack? _audio;

  static bool _real(String id) => id != 'auto' && id != 'no';

  /// The file's tracks are known: see [TrackChoice].
  void _onTracks(Tracks t) {
    final what = _open;
    if (what == null) return;
    final choice = TrackChoice.of(what.choiceKey);
    final audio = t.audio.where((a) => _real(a.id)).toList();
    if (_pickAudio && audio.isNotEmpty) {
      _pickAudio = false;
      _audio = choice.audio(audio, what.original);
      unawaited(player.setAudioTrack(_audio!));
    }
    final subs = t.subtitle.where((s) => _real(s.id)).toList();
    if (_pickSubtitles && !_pickAudio && subs.isNotEmpty) {
      _pickSubtitles = false;
      unawaited(player.setSubtitleTrack(choice.subtitle(subs, _audio)));
    }
  }

  /// Picked by hand. The subtitles follow the audio unless they were too.
  void chooseAudio(AudioTrack a) {
    final what = _last;
    if (what == null) return;
    final choice = TrackChoice.of(what.choiceKey)..pickAudio(a);
    _audio = a;
    unawaited(player.setAudioTrack(a));
    final subs = player.state.tracks.subtitle.where((s) => _real(s.id)).toList();
    unawaited(player.setSubtitleTrack(choice.subtitle(subs, a)));
  }

  void chooseSubtitle(SubtitleTrack s) {
    final what = _last;
    if (what == null) return;
    TrackChoice.of(what.choiceKey).pickSubtitle(s);
    unawaited(player.setSubtitleTrack(s));
  }

  void _onCompleted() {
    if (_open == null) return;
    if (endedEarly(_position, player.state.duration)) {
      failure.value = 'The stream stopped before the end.';
    } else {
      finished.value = true;
    }
  }

  /// A dropped connection looks like the end of the file to mpv.
  static bool endedEarly(Duration position, Duration duration) =>
      duration > Duration.zero && duration - position > const Duration(seconds: 90) && position.inSeconds < duration.inSeconds * 0.95;

  /// Opens [what] with the current login, at [at] or (the same title again)
  /// where it was.
  Future<void> open(VodPlayable what, {Duration? at, bool play = true}) async {
    final app = AppController.instance;
    final gw = app.gateway;
    final x = Xtream.of(app.settings);
    if (gw == null || !app.vpnUp) throw StateError('VPN is not connected');
    if (x == null) throw StateError('The playlist has no on-demand titles.');
    final url = gw.stream(what.kind == VodKind.movie ? x.movieUrl(what.id, what.ext) : x.episodeUrl(what.id, what.ext));
    final same = identical(what, _last);
    final start = at ?? (same ? _position : what.start ?? Duration.zero);
    final opens = ++_opens;
    _last = what;
    if (!same) _open = null; // the previous title's position isn't this one's
    _position = start;
    failure.value = null;
    finished.value = false;
    await ready;
    if (_disposed || opens != _opens) return;
    if (!same && player.state.playlist.medias.isNotEmpty) {
      // The next episode: let the provider see the previous stream end first,
      // or it may count both against the account's connections.
      await player.stop();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (_disposed || opens != _opens) return;
    }
    if (LivePlayer.hidden) {
      _resumeOnShow = true;
      return;
    }
    _resumeOnShow = false;
    _gatewayUrl = url;
    // No subtitles until _onTracks picks: mpv would turn on the file's default.
    await applyMpvProps(player, {'user-agent': kPlayerUserAgent, 'referrer': '', 'aid': 'auto', 'sid': 'no'});
    if (_disposed || opens != _opens) return;
    _open = what;
    _pickAudio = _pickSubtitles = true;
    _audio = null;
    _startingAt = start > Duration.zero ? start : null;
    // Always given: mpv keeps the last one for the next file otherwise.
    await player.open(Media(url, start: start), play: play);
  }

  Future<void> seek(Duration to) async {
    if (_open == null) return;
    final end = player.state.duration;
    if (end > Duration.zero && to > end - const Duration(seconds: 2)) to = end - const Duration(seconds: 2);
    if (to < Duration.zero) to = Duration.zero;
    _startingAt = null;
    _position = to;
    await player.seek(to);
  }

  /// Closes the stream but remembers the position.
  Future<void> suspend() async {
    _open = null;
    _opens++;
    failure.value = null;
    await player.stop();
  }

  /// See LivePlayer: mpv logs harmless errors too; going idle means it gave up.
  Future<void> _checkFailed() async {
    if (_checking || _open == null || failure.value != null || AppController.instance.resetting) return;
    _checking = true;
    final opens = _opens;
    bool stale() => _disposed || opens != _opens;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (stale() || !await isIdle(player) || stale()) return;
      final why = await explainStreamFailure(_gatewayUrl);
      if (!stale()) failure.value = why;
    } catch (_) {
      if (!stale()) failure.value = "The stream couldn't be opened.";
    } finally {
      _checking = false;
      if (!_disposed && opens != _opens) unawaited(_checkFailed());
    }
  }

  Future<void> dispose() {
    _all.remove(this);
    _disposed = true;
    _open = null;
    for (final s in _subs) {
      s.cancel();
    }
    failure.dispose();
    finished.dispose();
    return player.dispose();
  }
}
