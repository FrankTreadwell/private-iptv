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
import 'guide_preview.dart';
import 'live_player.dart';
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

const _headerH = 40.0;
const _spanHours = 30;

/// Name column width for the available screen width.
double _nameWFor(double w) => w < 600 ? 130.0 : 240.0;

/// How many minutes of the timeline fit on screen at once. The zoom is set so
/// this window fills the grid's width: about 2 hours on a PC or TV, less on a
/// phone, so programme blocks stay wide enough to read.
int _visibleMinFor(double gridW) => gridW < 500
    ? 60
    : gridW < 900
        ? 90
        : 120;

class _GuideScreenState extends State<GuideScreen> {
  final app = AppController.instance;
  final _vNames = ScrollController();
  final _vGrid = ScrollController();
  final _hHeader = ScrollController();
  final _hGrid = ScrollController();
  bool _sync = false;
  bool _onlyWithGuide = false;
  late int _origin; // unix seconds at the grid's left edge
  double _ppm = 10.0; // pixels per minute; set from the screen width in build
  bool _zoomSet = false;
  double _rowH = 84.0; // shorter on small screens (TV), set in build
  Timer? _tick;

  // ---- Selection: drives the preview and the info panel ----
  bool _withPreview = false; // set in build; off on narrow (phone portrait) screens
  bool _previewOn = true; // off while the full-screen player is open
  final _live = LivePlayer(); // the preview's player, lent to the full-screen player
  Channel? _selCh;
  Programme? _selProg; // null: whatever is on now

  void _select(Channel c, Programme? p) {
    if (identical(c, _selCh) && p?.start == _selProg?.start) return;
    setState(() {
      _selCh = c;
      _selProg = p;
    });
  }

  bool _isSelected(Channel c, Programme? p) => identical(c, _selCh) && p?.start == _selProg?.start;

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
    // Start at the current half hour (at most 15 min back), so the screen
    // shows what's on now and the next hour or two.
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final sinceSlot = now % 1800;
    final x = _xFor(now - (sinceSlot < 900 ? sinceSlot : 900));
    _hGrid.jumpTo(x.clamp(0.0, _hGrid.position.maxScrollExtent));
  }

  double _xFor(int sec) => (sec - _origin) / 60 * _ppm;

  /// Applies a new zoom (window resized / rotated) and keeps the same time at
  /// the left edge.
  void _setPpm(double ppm) {
    if (!_zoomSet) {
      _zoomSet = true; // first layout: _jumpToNow positions the grid
      _ppm = ppm;
      return;
    }
    if ((ppm - _ppm).abs() < 0.01) return;
    final old = _ppm;
    _ppm = ppm;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_hGrid.hasClients) return;
      _hGrid.jumpTo((_hGrid.offset / old * ppm).clamp(0.0, _hGrid.position.maxScrollExtent));
    });
  }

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
    _live.dispose();
    super.dispose();
  }

  Future<void> _play(List<Channel> list, int i) async {
    final why = !app.vpnUp
        ? 'VPN is down — playback blocked'
        : !Gateway.isRoutable(list[i].url)
            ? "This channel's link can't be played"
            : null;
    if (why != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
      return;
    }
    // The preview's player goes full screen with the stream still running
    // (no reload, and still one connection, since providers often allow only
    // one); the preview hides its picture meanwhile.
    final shared = _withPreview;
    setState(() => _previewOn = false);
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(channels: list, startIndex: i, live: shared ? _live : null)));
    if (!mounted) return;
    setState(() {
      _previewOn = true;
      // Back from full screen: keep showing whatever channel was last
      // watched there (it's still playing) instead of reloading the old one.
      final cur = _live.current;
      if (shared && cur != null && list.contains(cur) && !identical(cur, _selCh)) {
        _selCh = cur;
        _selProg = null;
      }
    });
  }

  /// Mouse/touch with the preview showing: the first tap selects (preview +
  /// details), a second tap on the same item acts. A TV remote selects by focus,
  /// so OK acts straight away.
  bool _tapSelects(Channel c, Programme? p) => _withPreview && !_isSelected(c, p);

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
          : LayoutBuilder(builder: (context, outer) {
              // Layouts: preview + details above the grid (PC, TV); beside it on
              // short wide screens (phone sideways); none on a phone held upright.
              final side = outer.maxWidth >= 600 && outer.maxHeight < 420 && outer.maxHeight >= 220;
              // Keep the guide off the screen edges (more on a TV, for overscan).
              final pad = outer.maxWidth < 600 || side
                  ? 8.0
                  : Device.isTv
                      ? 28.0
                      : 20.0;
              final w = outer.maxWidth - 2 * pad;
              final h = outer.maxHeight - 2 * pad;
              _withPreview = side || (w >= 600 && h >= 380);
              _rowH = h < 700 ? 64.0 : 84.0;
              final previewH = (h * 0.36).clamp(140.0, 340.0);
              final sideW = (w * 0.34).clamp(220.0, 360.0);
              final gridAreaW = side ? w - sideW - pad : w;
              final nameW = _nameWFor(gridAreaW);
              final gridW = (gridAreaW - nameW - 1).clamp(200.0, double.infinity);
              _setPpm(gridW / _visibleMinFor(gridW));
              final totalW = _spanHours * 60 * _ppm;
              final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
              final nowX = _xFor(nowSec);
              final compact = _rowH < 80;
              if (_withPreview && _selCh == null && list.isNotEmpty) _selCh = list.first;
              final preview = AspectRatio(
                aspectRatio: 16 / 9,
                child: GuidePreview(
                  live: _live,
                  channel: _selCh,
                  showVideo: _previewOn,
                  onTap: () {
                    final i = _selCh == null ? -1 : list.indexOf(_selCh!);
                    if (i >= 0) _play(list, i);
                  },
                ),
              );
              final info = _InfoPanel(
                channel: _selCh,
                programme: _selProg,
                rowProgrammes: _selCh == null ? const [] : _rowProgrammes(_selCh!),
                nowSec: nowSec,
                dayLabel: _dayLabel,
              );
              final grid = Column(
                  children: [
                    SizedBox(
                      height: _headerH,
                      child: Row(
                        children: [
                          SizedBox(width: nameW),
                          Expanded(
                            child: SingleChildScrollView(
                              controller: _hHeader,
                              scrollDirection: Axis.horizontal,
                              physics: const NeverScrollableScrollPhysics(),
                              child: _TimeHeader(origin: _origin, width: totalW, nowX: nowX, ppm: _ppm),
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
                            width: nameW,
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
                                    if (!f) return;
                                    _focusRow = i;
                                    _select(list[i], null);
                                  },
                                  onTap: () => _tapSelects(list[i], null) ? _select(list[i], null) : _play(list, i),
                                  // PC: long-press or right-click a channel name to fix its guide.
                                  onLongPress: app.canManage ? () => openGuideCorrection(context, list[i]) : null,
                                  onSecondaryTap: app.canManage ? () => openGuideCorrection(context, list[i]) : null,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10),
                                    alignment: Alignment.centerLeft,
                                    decoration: BoxDecoration(
                                      color: identical(list[i], _selCh) ? scheme.secondaryContainer : null,
                                      border: Border(bottom: BorderSide(color: scheme.outlineVariant, width: 0.5)),
                                    ),
                                    child: Text(list[i].name,
                                        maxLines: compact ? 2 : 3,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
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
                                        hScroll: _hGrid,
                                        nowSec: nowSec,
                                        nowX: nowX,
                                        compact: compact,
                                        rowSelected: identical(list[i], _selCh),
                                        selectedStart: _selProg?.start,
                                        // With the preview: first tap selects, the next one (or OK on a TV)
                                        // watches the channel. Details stay on long-press.
                                        onTap: (p) => _tapSelects(list[i], p)
                                            ? _select(list[i], p)
                                            : _withPreview
                                                ? _play(list, i)
                                                : _pick(list, i, p),
                                        onLongPress: (p) => _details(list, i, p),
                                        nodeFor: (p) => _blockNode(i, p.start),
                                        onFocus: (p) {
                                          _onBlockFocus(i, p);
                                          _select(list[i], p);
                                        },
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
                );
              return Padding(
                padding: EdgeInsets.all(pad),
                child: side
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: sideW,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [preview, SizedBox(height: pad), Expanded(child: info)],
                            ),
                          ),
                          SizedBox(width: pad),
                          Expanded(child: grid),
                        ],
                      )
                    : Column(
                        children: [
                          if (_withPreview) ...[
                            SizedBox(
                              height: previewH,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [preview, SizedBox(width: pad), Expanded(child: info)],
                              ),
                            ),
                            SizedBox(height: pad * 0.75),
                          ],
                          Expanded(child: grid),
                        ],
                      ),
              );
            }),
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

  List<Programme> _rowProgrammes(Channel c) => app.epg?.range(c, _origin, _origin + _spanHours * 3600).toList(growable: false) ?? const [];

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
  const _TimeHeader({required this.origin, required this.width, required this.nowX, required this.ppm});
  final int origin;
  final double width, nowX, ppm;

  @override
  Widget build(BuildContext context) {
    const slots = (_spanHours * 2);
    final style = Theme.of(context).textTheme.titleSmall;
    return SizedBox(
      width: width,
      height: _headerH,
      child: Stack(
        children: [
          for (var i = 0; i < slots; i++)
            Positioned(
              left: i * 30 * ppm,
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

/// Details of the selected show, beside the preview.
class _InfoPanel extends StatelessWidget {
  const _InfoPanel({
    required this.channel,
    required this.programme,
    required this.rowProgrammes,
    required this.nowSec,
    required this.dayLabel,
  });
  final Channel? channel;
  final Programme? programme; // null: whatever is on now
  final List<Programme> rowProgrammes;
  final int nowSec;
  final String Function(DateTime) dayLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    Programme? shown = programme;
    if (shown == null) {
      for (final p in rowProgrammes) {
        if (p.start <= nowSec && nowSec < p.stop) {
          shown = p;
          break;
        }
      }
    }
    Programme? next;
    if (shown != null) {
      for (final p in rowProgrammes) {
        if (p.start >= shown.stop) {
          next = p;
          break;
        }
      }
    }
    final live = shown != null && shown.start <= nowSec && nowSec < shown.stop;
    final hint = channel == null
        ? ''
        : Device.isTv
            ? 'Press OK to watch'
            : 'Click again or click the picture to watch';

    return LayoutBuilder(builder: (context, box) {
      final tight = box.maxHeight < 210; // TV-sized panel: drop the "Next" line
      final tiny = box.maxHeight < 160; // phone sideways: also drop description and hint
      return Container(
        padding: tiny
            ? const EdgeInsets.fromLTRB(12, 8, 12, 8)
            : tight
                ? const EdgeInsets.fromLTRB(16, 10, 16, 10)
                : const EdgeInsets.fromLTRB(20, 14, 20, 14),
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: channel == null
            ? const SizedBox.shrink()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child:
                            Text(channel!.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(width: 12),
                      Text(hhmm(DateTime.fromMillisecondsSinceEpoch(nowSec * 1000)),
                          style: text.titleMedium?.copyWith(color: scheme.tertiary, fontWeight: FontWeight.w700)),
                    ],
                  ),
                  SizedBox(height: tiny ? 2 : 6),
                  Text(
                    shown == null ? 'No guide data' : (shown.title.isEmpty ? '(untitled)' : shown.title),
                    maxLines: tiny ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: (tiny
                            ? text.titleMedium
                            : tight
                                ? text.titleLarge
                                : text.headlineSmall)
                        ?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700),
                  ),
                  if (shown != null) ...[
                    SizedBox(height: tiny ? 2 : 4),
                    Text('${live ? 'On now' : dayLabel(shown.startTime)} · ${timeRange(shown)}', style: text.titleSmall),
                  ],
                  if (next != null && !tight) ...[
                    const SizedBox(height: 6),
                    Text('Next: ${next.title.isEmpty ? '(untitled)' : next.title} · ${hhmm(next.startTime)}',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                  if (!tiny) ...[
                    if (shown != null && shown.desc.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Flexible(
                        child: Text(shown.desc, overflow: TextOverflow.fade, style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                      ),
                    ] else
                      const Spacer(),
                    const SizedBox(height: 6),
                    Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelLarge?.copyWith(color: scheme.tertiary)),
                  ],
                ],
              ),
      );
    });
  }
}

class _GuideRow extends StatelessWidget {
  const _GuideRow({
    required this.programmes,
    required this.xFor,
    required this.hScroll,
    required this.nowSec,
    required this.nowX,
    required this.onTap,
    required this.onLongPress,
    required this.nodeFor,
    required this.onFocus,
    required this.compact,
    required this.rowSelected,
    required this.selectedStart,
    this.autofocusLive = false,
  });
  final List<Programme> programmes;
  final double Function(int) xFor;
  final ScrollController hScroll;
  final bool compact, rowSelected;
  final int? selectedStart; // null: the live show is the selected one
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
                left: xFor(p.start).clamp(0.0, double.infinity),
                width: (xFor(p.stop) - xFor(p.start).clamp(0.0, double.infinity)).clamp(2.0, double.infinity),
                hScroll: hScroll,
                live: p.start <= nowSec && nowSec < p.stop,
                compact: compact,
                selected: rowSelected && (selectedStart == null ? p.start <= nowSec && nowSec < p.stop : p.start == selectedStart),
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
    required this.left,
    required this.width,
    required this.hScroll,
    required this.live,
    required this.compact,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    required this.focusNode,
    required this.onFocus,
    this.autofocus = false,
  });
  final Programme p;
  final double left, width; // the block's position in the timeline
  final ScrollController hScroll;
  final bool live, compact, selected, autofocus;
  final VoidCallback onTap, onLongPress, onFocus;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5),
      child: Material(
        color: selected
            ? scheme.tertiaryContainer
            : live
                ? scheme.primaryContainer
                : scheme.surfaceContainerHighest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: selected ? BorderSide(color: scheme.tertiary, width: 2) : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: autofocus,
          focusNode: focusNode,
          onFocusChange: (f) {
            if (f) onFocus();
          },
          onTap: onTap,
          onLongPress: onLongPress,
          // A show that started before the visible left edge keeps its text
          // pinned to that edge, so the title stays readable.
          child: ListenableBuilder(
            listenable: hScroll,
            builder: (context, child) {
              final offset = hScroll.hasClients ? hScroll.offset : 0.0;
              final shift = (offset - left).clamp(0.0, (width - 80).clamp(0.0, double.infinity));
              return Padding(padding: EdgeInsets.only(left: shift), child: child);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(p.title.isEmpty ? '(untitled)' : p.title,
                      maxLines: compact ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.15)),
                  const SizedBox(height: 2),
                  Text(timeRange(p), maxLines: 1, overflow: TextOverflow.clip, style: Theme.of(context).textTheme.bodyMedium),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
