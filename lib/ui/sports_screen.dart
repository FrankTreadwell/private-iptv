import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import '../core/epg.dart';
import '../core/gateway.dart';
import '../core/m3u.dart';
import '../core/sports.dart';
import 'player_screen.dart';

/// Sports hub: the day's games (from ESPN's scoreboard, through the VPN),
/// each with the playlist channels it's on. Only channels the active profile
/// can see are offered; favorites first, then US/UK channels.
class SportsScreen extends StatefulWidget {
  const SportsScreen({super.key});

  @override
  State<SportsScreen> createState() => _SportsScreenState();
}

const _sportIcons = <String, IconData>{
  'Football': Icons.sports_football,
  'Basketball': Icons.sports_basketball,
  'Baseball': Icons.sports_baseball,
  'Hockey': Icons.sports_hockey,
  'Soccer': Icons.sports_soccer,
  'MMA': Icons.sports_mma,
  'Racing': Icons.sports_motorsports,
};

class _SportsScreenState extends State<SportsScreen> {
  final app = AppController.instance;
  int _day = 0; // days from today, -1…6
  String _sport = ''; // '' = all
  final _games = <int, List<Game>>{}; // by day
  final _loading = <int>{};
  String? _error;
  Timer? _tick;

  ChannelIndex? _idx;
  List<Channel>? _idxFor;
  GuideIndex? _guide;
  (Epg?, int, List<Channel>?)? _guideFor;
  int _favs = 0;

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
    _load(0);
    // Live scores: refresh today's games every minute while open.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_day == 0 && mounted) _load(0, quiet: true);
    });
  }

  @override
  void dispose() {
    app.removeListener(_onApp);
    _tick?.cancel();
    super.dispose();
  }

  void _onApp() {
    if (!mounted) return;
    final favs = Object.hashAll(app.settings.favorites);
    final changed = !identical(app.visiblePlaylist?.channels, _idxFor) || !identical(app.epg, _guideFor?.$1) || favs != _favs;
    setState(() {
      if (changed) {
        for (final e in _games.entries) {
          _match(e.key, e.value);
        }
      }
    });
    if (app.vpnUp && _error != null && !_games.containsKey(_day)) _load(_day);
  }

  DateTime _date(int offset) {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day + offset);
  }

  Future<String> _fetch(String url) async {
    final gw = app.gateway;
    if (gw == null || !app.vpnUp) throw StateError('VPN is down');
    return utf8.decode(await AppController.fetchViaVpn(gw.fetch(url), timeout: const Duration(seconds: 20)), allowMalformed: true);
  }

  Future<void> _load(int day, {bool quiet = false}) async {
    if (_loading.contains(day)) return;
    if (!app.vpnUp) {
      setState(() => _error = 'The VPN is down, so games can\'t be loaded.');
      return;
    }
    setState(() {
      _loading.add(day);
      if (!quiet) _error = null;
    });
    try {
      final games = await loadGames(_date(day), _fetch);
      _match(day, games);
      if (!mounted) return;
      setState(() {
        _games[day] = games;
        if (games.isEmpty && !quiet) _error = null;
      });
    } catch (e) {
      if (mounted && !quiet) setState(() => _error = 'Couldn\'t load games: $e');
    } finally {
      if (mounted) setState(() => _loading.remove(day));
    }
  }

  /// Attaches channels to [games], reusing the playlist/guide indexes.
  void _match(int day, List<Game> games) {
    final channels = app.visiblePlaylist?.channels ?? const <Channel>[];
    if (_idx == null || !identical(_idxFor, app.visiblePlaylist?.channels)) {
      _idx = ChannelIndex(channels);
      _idxFor = app.visiblePlaylist?.channels;
    }
    final epg = app.epg;
    final key = (epg, day, app.visiblePlaylist?.channels);
    if (_guideFor != key) {
      final d = _date(day);
      _guide = epg == null ? null : GuideIndex(epg, channels, d.subtract(const Duration(hours: 3)), d.add(const Duration(hours: 30)));
      _guideFor = key;
    }
    _favs = Object.hashAll(app.settings.favorites);
    matchChannels(games, _idx!, _guide, isFavorite: app.isFavorite);
  }

  void _pickDay(int d) {
    setState(() => _day = d);
    if (!_games.containsKey(d)) _load(d);
  }

  void _play(Game g, int j) {
    final ch = g.channels[j];
    final why = !app.vpnUp
        ? 'VPN is down — playback blocked'
        : !Gateway.isRoutable(ch.url)
            ? "This channel's link can't be played"
            : null;
    if (why != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
      return;
    }
    // Channel up/down in the player moves between this game's channels.
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(channels: g.channels, startIndex: j)));
  }

  void _allChannels(Game g) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('Watch ${g.title}', style: Theme.of(ctx).textTheme.titleLarge),
              ),
              for (var j = 0; j < g.channels.length; j++)
                ListTile(
                  autofocus: j == 0,
                  leading: Icon(app.isFavorite(g.channels[j]) ? Icons.star : Icons.play_arrow),
                  title: Text(g.channels[j].name),
                  onTap: () {
                    Navigator.pop(ctx);
                    _play(g, j);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final games = _games[_day];
    final sportsToday = {for (final g in games ?? const <Game>[]) g.league.sport};
    final sports = [
      for (final s in kSportOrder)
        if (sportsToday.contains(s)) s
    ];
    if (_sport.isNotEmpty && !sportsToday.contains(_sport)) _sport = '';
    final shown = (games ?? const <Game>[]).where((g) => _sport.isEmpty || g.league.sport == _sport).toList();
    final live = shown.where((g) => g.state == GameState.live).toList();
    final upcoming = shown.where((g) => g.state == GameState.pre).toList();
    final done = shown.where((g) => g.state == GameState.post).toList();
    final pad = Device.isTv ? 28.0 : 16.0;
    final busy = _loading.contains(_day);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Sports'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: busy ? null : () => _load(_day)),
        ],
        bottom: busy ? const PreferredSize(preferredSize: Size.fromHeight(2), child: LinearProgressIndicator()) : null,
      ),
      body: LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth - 2 * pad;
        final cols = w >= 1500
            ? 3
            : w >= 900
                ? 2
                : 1;
        final cardW = (w - (cols - 1) * 12) / cols;
        Widget grid(List<Game> list, {bool focusFirst = false}) => Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (var i = 0; i < list.length; i++)
                  SizedBox(
                    width: cardW,
                    child: _GameCard(
                      game: list[i],
                      autofocus: focusFirst && i == 0 && Device.isTv,
                      onPlay: _play,
                      onMore: _allChannels,
                      isFavorite: app.isFavorite,
                    ),
                  ),
              ],
            );

        return ListView(
          padding: EdgeInsets.fromLTRB(pad, 8, pad, pad),
          children: [
            _DayStrip(day: _day, dateOf: _date, onPick: _pickDay),
            const SizedBox(height: 12),
            if (sports.length > 1)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(label: const Text('All'), selected: _sport.isEmpty, onSelected: (_) => setState(() => _sport = '')),
                  for (final s in sports)
                    ChoiceChip(
                      avatar: Icon(_sportIcons[s], size: 18),
                      label: Text(s),
                      selected: _sport == s,
                      onSelected: (_) => setState(() => _sport = s),
                    ),
                ],
              ),
            if (games == null)
              _message(busy ? 'Loading games through the VPN…' : (_error ?? ''), busy)
            else if (shown.isEmpty)
              _message(_error ?? 'No games on this day.', false)
            else ...[
              if (live.isNotEmpty) ...[_heading('Live now', live.length, live: true), grid(live, focusFirst: true)],
              if (upcoming.isNotEmpty) ...[_heading('Coming up', upcoming.length), grid(upcoming, focusFirst: live.isEmpty)],
              if (done.isNotEmpty) ...[_heading('Final', done.length), grid(done, focusFirst: live.isEmpty && upcoming.isEmpty)],
            ],
          ],
        );
      }),
    );
  }

  Widget _heading(String s, int n, {bool live = false}) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 20, 2, 10),
      child: Row(
        children: [
          if (live) ...[
            Container(width: 10, height: 10, decoration: const BoxDecoration(color: Colors.redAccent, shape: BoxShape.circle)),
            const SizedBox(width: 8),
          ],
          Text(s.toUpperCase(), style: text.titleMedium?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.8)),
          const SizedBox(width: 8),
          Text('$n', style: text.titleMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  Widget _message(String s, bool busy) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 60),
        child: Column(
          children: [
            busy ? const CircularProgressIndicator() : const Icon(Icons.sports_score, size: 48),
            const SizedBox(height: 12),
            Text(s, textAlign: TextAlign.center),
          ],
        ),
      );
}

class _DayStrip extends StatelessWidget {
  const _DayStrip({required this.day, required this.dateOf, required this.onPick});
  final int day;
  final DateTime Function(int) dateOf;
  final ValueChanged<int> onPick;

  static const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return SizedBox(
      height: 62,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: 8,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final d = i - 1;
          final date = dateOf(d);
          final label = switch (d) { -1 => 'Yesterday', 0 => 'Today', 1 => 'Tomorrow', _ => _wd[date.weekday - 1] };
          final sel = d == day;
          return Material(
            color: sel ? scheme.primaryContainer : scheme.surfaceContainerHigh,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: sel ? BorderSide(color: scheme.primary, width: 1.5) : BorderSide.none,
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => onPick(d),
              child: Container(
                width: 104,
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(label, style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    Text('${_wd[date.weekday - 1]} ${date.day} ${_mo[date.month - 1]}', style: text.bodySmall),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _GameCard extends StatelessWidget {
  const _GameCard({required this.game, required this.onPlay, required this.onMore, required this.isFavorite, this.autofocus = false});
  final Game game;
  final void Function(Game, int) onPlay;
  final void Function(Game) onMore;
  final bool Function(Channel) isFavorite;
  final bool autofocus;

  static const _maxChips = 4;

  Color _tint(int? rgb, Color fallback) {
    if (rgb == null) return fallback;
    return Color.lerp(Color(0xFF000000 | rgb), Colors.black, 0.45)!;
  }

  @override
  Widget build(BuildContext context) {
    final g = game;
    final text = Theme.of(context).textTheme;
    const base = Color(0xFF1C1F24);
    final left = _tint(g.away?.color, const Color(0xFF263238));
    final right = _tint(g.home?.color, const Color(0xFF37474F));
    const white = Colors.white;
    const dim = Color(0xB3FFFFFF);
    final live = g.state == GameState.live;
    final noChannels = g.channels.isEmpty;

    return Material(
      color: base,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        autofocus: autofocus,
        onTap: noChannels
            ? () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No channel in your playlist was found for this game.')))
            : () => onPlay(g, 0),
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: [left, base, right], stops: const [0, 0.5, 1]),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _Badge(text: g.league.short),
                    const SizedBox(width: 8),
                    if (live)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(color: Colors.redAccent, borderRadius: BorderRadius.circular(4)),
                        child: const Text('LIVE', style: TextStyle(color: white, fontWeight: FontWeight.w800, fontSize: 12)),
                      ),
                    if (live) const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        g.state == GameState.pre ? '${g.status}${_dayNote(g.start)}' : g.status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleSmall?.copyWith(color: white, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (g.isMatchup) ...[
                  _TeamRow(team: g.away!, showScore: g.state != GameState.pre, lead: _leads(g.away!, g.home!)),
                  const SizedBox(height: 6),
                  _TeamRow(team: g.home!, showScore: g.state != GameState.pre, lead: _leads(g.home!, g.away!)),
                ] else
                  Text(g.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleLarge?.copyWith(color: white, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                if (noChannels)
                  Text(
                    g.networks.isEmpty ? 'Not found on your channels' : 'On ${g.networks.join(', ')} · not found on your channels',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall?.copyWith(color: dim),
                  )
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var j = 0; j < g.channels.length && j < _maxChips; j++)
                        _ChannelChip(label: g.channels[j].name, star: isFavorite(g.channels[j]), onTap: () => onPlay(g, j)),
                      if (g.channels.length > _maxChips) _ChannelChip(label: '+${g.channels.length - _maxChips} more', onTap: () => onMore(g)),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static bool _leads(Team a, Team b) {
    final x = int.tryParse(a.score), y = int.tryParse(b.score);
    return x != null && y != null && x > y;
  }

  static String _dayNote(DateTime t) {
    final n = DateTime.now();
    final d = DateTime(t.year, t.month, t.day).difference(DateTime(n.year, n.month, n.day)).inDays;
    return d == 0 || d.abs() > 1 ? '' : (d == 1 ? ' · tomorrow' : ' · yesterday');
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(color: const Color(0x33FFFFFF), borderRadius: BorderRadius.circular(4)),
        child: Text(text, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
      );
}

class _TeamRow extends StatelessWidget {
  const _TeamRow({required this.team, required this.showScore, required this.lead});
  final Team team;
  final bool showScore, lead;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final gw = AppController.instance.gateway;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Row(
      children: [
        SizedBox.square(
          dimension: 30,
          child: gw != null && team.logo.isNotEmpty
              ? Image.network(
                  gw.fetch(team.logo), // logos go through the VPN too
                  cacheWidth: (30 * dpr).round(),
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Icon(Icons.shield, color: Colors.white54),
                )
              : const Icon(Icons.shield, color: Colors.white54),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(team.name,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w700)),
        ),
        if (showScore) Text(team.score, style: text.titleLarge?.copyWith(color: lead ? Colors.white : const Color(0xB3FFFFFF), fontWeight: FontWeight.w800)),
      ],
    );
  }
}

class _ChannelChip extends StatelessWidget {
  const _ChannelChip({required this.label, required this.onTap, this.star = false});
  final String label;
  final VoidCallback onTap;
  final bool star;

  @override
  Widget build(BuildContext context) => Material(
        color: const Color(0x26FFFFFF),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(star ? Icons.star : Icons.play_arrow, size: 15, color: star ? Colors.amber : Colors.white),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 200),
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13)),
                ),
              ],
            ),
          ),
        ),
      );
}
