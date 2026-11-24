import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import '../core/epg.dart';
import '../core/gateway.dart';
import '../core/m3u.dart';
import 'player_screen.dart';
import 'favorites_guide_screen.dart';
import 'settings_screen.dart';

/// Classic EPG grid: channel names on the left, a horizontally scrolling
/// timeline on the right. Rows are virtualized; the name column, the grid and
/// the time header scroll in lockstep.
class GuideScreen extends StatefulWidget {
  const GuideScreen({super.key, required this.channels});
  final List<Channel> channels;

  @override
  State<GuideScreen> createState() => _GuideScreenState();
}

const _rowH = 56.0;
const _nameW = 190.0;
const _headerH = 32.0;
const _pxPerMin = 4.0; // 2 hours ≈ 480 px
const _spanHours = 30;

class _GuideScreenState extends State<GuideScreen> {
  final app = AppController.instance;
  final _vNames = ScrollController();
  final _vGrid = ScrollController();
  final _hHeader = ScrollController();
  final _hGrid = ScrollController();
  bool _sync = false;
  bool _onlyWithGuide = false;
  late int _origin; // unix seconds at the grid's left edge
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final floored = DateTime(now.year, now.month, now.day, now.hour, now.minute >= 30 ? 30 : 0);
    _origin = floored.subtract(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000;
    _link(_vNames, _vGrid);
    _link(_vGrid, _vNames);
    _link(_hGrid, _hHeader);
    _link(_hHeader, _hGrid);
    app.addListener(_onApp);
    _tick = Timer.periodic(const Duration(seconds: 30), (_) => setState(() {}));
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToNow());
  }

  void _link(ScrollController from, ScrollController to) {
    from.addListener(() {
      if (_sync || !to.hasClients) return;
      _sync = true;
      to.jumpTo(from.offset.clamp(0.0, to.position.maxScrollExtent));
      _sync = false;
    });
  }

  void _onApp() => setState(() {});

  void _jumpToNow() {
    if (!_hGrid.hasClients) return;
    final x = _xFor(DateTime.now().millisecondsSinceEpoch ~/ 1000) - 80;
    _hGrid.jumpTo(x.clamp(0.0, _hGrid.position.maxScrollExtent));
  }

  double _xFor(int sec) => (sec - _origin) / 60 * _pxPerMin;

  @override
  void dispose() {
    app.removeListener(_onApp);
    _tick?.cancel();
    for (final c in [_vNames, _vGrid, _hHeader, _hGrid]) {
      c.dispose();
    }
    for (final n in [..._nodes.values, ..._nameNodes.values]) {
      n.dispose();
    }
    super.dispose();
  }

  void _play(List<Channel> list, int i) {
    final why = !app.vpnUp
        ? 'VPN is down — playback blocked'
        : !Gateway.isRoutable(list[i].url)
            ? "This channel's link can't be played"
            : null;
    if (why != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(channels: list, startIndex: i)));
  }

  /// Picking a programme: if it's on now, just watch the channel; otherwise
  /// show its details (with a Watch button that has remote focus).
  void _pick(List<Channel> list, int i, Programme p) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (p.start <= now && now < p.stop) {
      _play(list, i);
    } else {
      _details(list, i, p);
    }
  }

  void _details(List<Channel> list, int i, Programme p) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.title.isEmpty ? '(untitled)' : p.title, style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text('${list[i].name} · ${_dayLabel(p.startTime)} ${timeRange(p)}'),
            if (p.desc.isNotEmpty) ...[const SizedBox(height: 12), Text(p.desc)],
            const SizedBox(height: 16),
            FilledButton.icon(
              autofocus: true, // TV remote: OK watches straight away
              onPressed: app.vpnUp
                  ? () {
                      Navigator.pop(ctx);
                      _play(list, i);
                    }
                  : null,
              icon: const Icon(Icons.play_arrow),
              label: Text(app.vpnUp ? 'Watch ${list[i].name}' : 'VPN down — playback blocked'),
            ),
            if (app.canManage) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  openGuideCorrection(context, list[i]);
                },
                icon: const Icon(Icons.edit_calendar),
                label: const Text('Wrong guide? Fix it for this channel'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _dayLabel(DateTime t) {
    final now = DateTime.now();
    final d = DateTime(t.year, t.month, t.day).difference(DateTime(now.year, now.month, now.day)).inDays;
    return d == 0
        ? 'Today'
        : d == 1
            ? 'Tomorrow'
            : d == -1
                ? 'Yesterday'
                : '${t.day}/${t.month}';
  }

  @override
  Widget build(BuildContext context) {
    final epg = app.epg;
    final list = epg == null || !_onlyWithGuide ? widget.channels : widget.channels.where((c) => epg.forChannel(c).isNotEmpty).toList();
    const totalW = _spanHours * 60 * _pxPerMin;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final nowX = _xFor(nowSec);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('TV guide'),
        actions: [
          IconButton(tooltip: 'Jump to now', icon: const Icon(Icons.schedule), onPressed: _jumpToNow),
          IconButton(
            tooltip: _onlyWithGuide ? 'Show all channels' : 'Only channels with guide data',
            icon: Icon(_onlyWithGuide ? Icons.filter_alt : Icons.filter_alt_outlined),
            onPressed: () => setState(() => _onlyWithGuide = !_onlyWithGuide),
          ),
          if (app.canManage)
            IconButton(
              tooltip: 'Find guide for favorites',
              icon: const Icon(Icons.manage_search),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FavoritesGuideScreen())),
            ),
          IconButton(
            tooltip: 'Reload guide',
            icon: const Icon(Icons.refresh),
            onPressed: app.epgLoading || !app.vpnUp ? null : app.loadEpg,
          ),
          if (app.canManage)
            IconButton(
              tooltip: 'Guide settings',
              icon: const Icon(Icons.settings),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
            ),
        ],
        bottom: app.epgLoading ? const PreferredSize(preferredSize: Size.fromHeight(2), child: LinearProgressIndicator()) : null,
      ),
      body: epg == null
          ? _empty()
          : Column(
              children: [
                SizedBox(
                  height: _headerH,
                  child: Row(
                    children: [
                      const SizedBox(width: _nameW),
                      Expanded(
                        child: SingleChildScrollView(
                          controller: _hHeader,
                          scrollDirection: Axis.horizontal,
                          physics: const NeverScrollableScrollPhysics(),
                          child: _TimeHeader(origin: _origin, width: totalW, nowX: nowX),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: Row(
                    children: [
                      SizedBox(
                        width: _nameW,
                        child: Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onKeyEvent: (_, e) => _gridKey(e, list),
                          child: ListView.builder(
                          controller: _vNames,
                          itemCount: list.length,
                          itemExtent: _rowH,
                          itemBuilder: (_, i) => InkWell(
                            focusNode: _nameNode(i),
                            onFocusChange: (f) {
                              if (f) _focusRow = i;
                            },
                            onTap: () => _play(list, i),
                            // PC: long-press or right-click a channel name to fix its guide.
                            onLongPress: app.canManage ? () => openGuideCorrection(context, list[i]) : null,
                            onSecondaryTap: app.canManage ? () => openGuideCorrection(context, list[i]) : null,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              alignment: Alignment.centerLeft,
                              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant, width: 0.5))),
                              child: Text(list[i].name, maxLines: 2, overflow: TextOverflow.ellipsis),
                            ),
                          ),
                        ),
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onKeyEvent: (_, e) => _gridKey(e, list),
                          child: Scrollbar(
                          controller: _hGrid,
                          child: SingleChildScrollView(
                            controller: _hGrid,
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: totalW,
                              child: ListView.builder(
                                controller: _vGrid,
                                itemCount: list.length,
                                itemExtent: _rowH,
                                itemBuilder: (_, i) => _GuideRow(
                                  programmes: _rowProgrammes(list[i]),
                                  xFor: _xFor,
                                  nowSec: nowSec,
                                  nowX: nowX,
                                  onTap: (p) => _pick(list, i, p),
                                  onLongPress: (p) => _details(list, i, p),
                                  nodeFor: (p) => _blockNode(i, p.start),
                                  onFocus: (p) => _onBlockFocus(i, p),
                                  // TV: start with the first channel's current show focused.
                                  autofocusLive: i == 0 && Device.isTv,
                                ),
                              ),
                            ),
                          ),
                        ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  // ---- Remote control: Up/Down stay at the same time of day ----
  // Flutter's default picks the geometrically nearest box, which in a guide
  // is often a show that already ended, half off-screen.

  final _nodes = <(int, int), FocusNode>{};
  final _nameNodes = <int, FocusNode>{};
  int _focusRow = 0;
  int? _cursor; // the time (unix s) the remote is "at"
  bool _vertical = false;

  List<Programme> _rowProgrammes(Channel c) =>
      app.epg?.range(c, _origin, _origin + _spanHours * 3600).toList(growable: false) ?? const [];

  FocusNode _blockNode(int row, int start) => _nodes.putIfAbsent((row, start), FocusNode.new);
  FocusNode _nameNode(int row) => _nameNodes.putIfAbsent(row, FocusNode.new);

  void _onBlockFocus(int row, Programme p) {
    _focusRow = row;
    if (!_vertical || _cursor == null) {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      _cursor = p.start <= now && now < p.stop ? now : p.start;
    }
    _vertical = false;
  }

  KeyEventResult _gridKey(KeyEvent e, List<Channel> list) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final dir = e.logicalKey == LogicalKeyboardKey.arrowDown
        ? 1
        : e.logicalKey == LogicalKeyboardKey.arrowUp
            ? -1
            : 0;
    if (dir == 0) return KeyEventResult.ignored;
    final t = _focusRow + dir;
    if (t < 0) return KeyEventResult.ignored; // up from the top row: app bar
    if (t >= list.length) return KeyEventResult.handled;
    final cursor = _cursor ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    Programme? target;
    for (final p in _rowProgrammes(list[t])) {
      if (p.start <= cursor && cursor < p.stop) {
        target = p;
        break;
      }
    }
    // No show at that time: land on the channel's name instead.
    final node = target != null ? _blockNode(t, target.start) : _nameNode(t);
    void go() {
      final ctx = node.context;
      if (ctx == null) return;
      _vertical = true;
      _focusRow = t;
      node.requestFocus();
      Scrollable.ensureVisible(ctx,
          duration: const Duration(milliseconds: 120),
          alignmentPolicy: dir > 0 ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd : ScrollPositionAlignmentPolicy.keepVisibleAtStart);
    }

    if (node.context != null) {
      go();
    } else {
      // Row not built yet: scroll it in, then focus.
      _vGrid.jumpTo((_vGrid.offset + dir * _rowH).clamp(0.0, _vGrid.position.maxScrollExtent));
      WidgetsBinding.instance.addPostFrameCallback((_) => go());
    }
    return KeyEventResult.handled;
  }

  Widget _empty() {
    final msg = app.epgLoading
        ? 'Downloading the guide through the VPN…'
        : app.managedByPc
            ? (app.epgError ?? 'Waiting for the guide from your PC…')
            : (app.epgError ?? 'No guide loaded yet. Add an EPG URL in settings.');
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.calendar_view_day, size: 48),
            const SizedBox(height: 12),
            Text(msg, textAlign: TextAlign.center),
            if (app.canManage) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
                icon: const Icon(Icons.settings),
                label: const Text('Guide settings'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TimeHeader extends StatelessWidget {
  const _TimeHeader({required this.origin, required this.width, required this.nowX});
  final int origin;
  final double width, nowX;

  @override
  Widget build(BuildContext context) {
    const slots = (_spanHours * 2);
    final style = Theme.of(context).textTheme.labelMedium;
    return SizedBox(
      width: width,
      height: _headerH,
      child: Stack(
        children: [
          for (var i = 0; i < slots; i++)
            Positioned(
              left: i * 30 * _pxPerMin,
              top: 0,
              bottom: 0,
              child: Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Center(
                  child: Text(hhmm(DateTime.fromMillisecondsSinceEpoch((origin + i * 1800) * 1000)), style: style),
                ),
              ),
            ),
          Positioned(left: nowX - 1, top: 0, bottom: 0, child: Container(width: 2, color: Colors.redAccent)),
        ],
      ),
    );
  }
}

class _GuideRow extends StatelessWidget {
  const _GuideRow({
    required this.programmes,
    required this.xFor,
    required this.nowSec,
    required this.nowX,
    required this.onTap,
    required this.onLongPress,
    required this.nodeFor,
    required this.onFocus,
    this.autofocusLive = false,
  });
  final List<Programme> programmes;
  final double Function(int) xFor;
  final int nowSec;
  final double nowX;
  final ValueChanged<Programme> onTap, onLongPress, onFocus;
  final FocusNode Function(Programme) nodeFor;
  final bool autofocusLive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: scheme.outlineVariant, width: 0.5))),
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          if (programmes.isEmpty)
            Positioned(
              left: nowX + 8,
              top: 0,
              bottom: 0,
              child: Center(child: Text('No guide data', style: TextStyle(color: scheme.outline))),
            ),
          for (final p in programmes)
            Positioned(
              left: xFor(p.start).clamp(0.0, double.infinity),
              width: (xFor(p.stop) - xFor(p.start).clamp(0.0, double.infinity)).clamp(2.0, double.infinity),
              top: 3,
              bottom: 3,
              child: _Block(
                p: p,
                live: p.start <= nowSec && nowSec < p.stop,
                autofocus: autofocusLive && p.start <= nowSec && nowSec < p.stop,
                onTap: () => onTap(p),
                onLongPress: () => onLongPress(p),
                focusNode: nodeFor(p),
                onFocus: () => onFocus(p),
              ),
            ),
          Positioned(left: nowX - 1, top: 0, bottom: 0, child: IgnorePointer(child: Container(width: 2, color: Colors.redAccent))),
        ],
      ),
    );
  }
}

class _Block extends StatelessWidget {
  const _Block({
    required this.p,
    required this.live,
    required this.onTap,
    required this.onLongPress,
    required this.focusNode,
    required this.onFocus,
    this.autofocus = false,
  });
  final Programme p;
  final bool live, autofocus;
  final VoidCallback onTap, onLongPress, onFocus;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5),
      child: Material(
        color: live ? scheme.primaryContainer : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: autofocus,
          focusNode: focusNode,
          onFocusChange: (f) {
            if (f) onFocus();
          },
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(p.title.isEmpty ? '(untitled)' : p.title,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(timeRange(p), maxLines: 1, overflow: TextOverflow.clip, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
