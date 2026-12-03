import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import '../core/epg.dart';
import '../core/gateway.dart';
import '../core/locals.dart';
import '../core/m3u.dart';
import 'player_screen.dart';
import 'route_rebuild.dart';

/// Local stations: pick cities, see the stations within a radius of them
/// (network affiliates plus regional news and sports channels) that are in
/// the playlist, with what's on now. Only channels the active profile can
/// see are offered. Cities and radius are this device's own.
class LocalsScreen extends StatefulWidget {
  const LocalsScreen({super.key});

  @override
  State<LocalsScreen> createState() => _LocalsScreenState();
}

const kLocalRadii = [15, 30, 50, 75];

const _networkColors = <String, int>{
  'ABC': 0xFF212121,
  'NBC': 0xFF6A1B9A,
  'CBS': 0xFF1565C0,
  'FOX': 0xFF37474F,
  'PBS': 0xFF2E7D32,
  'CW': 0xFF00796B,
  'Telemundo': 0xFFC62828,
  'Univision': 0xFFAD1457,
  'UniMás': 0xFFAD1457,
  'ION': 0xFF0277BD,
  'MyNetworkTV': 0xFF5D4037,
  'CBC': 0xFFB71C1C,
};

Color _stationColor(LocalStation s) => Color(switch (s.kind) {
      StationKind.news => 0xFFE65100,
      StationKind.sports => 0xFF283593,
      StationKind.broadcast => _networkColors[s.network] ?? 0xFF455A64,
    });

class _LocalsScreenState extends State<LocalsScreen> with RebuildWhenVisible {
  final app = AppController.instance;
  LocalMatches? _matches;
  List<Channel>? _matchedFor;
  int _gen = 0;
  bool _matching = false;
  Timer? _tick;

  /// TV: the station whose streams have the focus (select on a card opens
  /// it, Back or moving off closes it).
  String? _open;

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
    _rematch();
    // What's on now.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) => rebuild());
  }

  @override
  void dispose() {
    app.removeListener(_onApp);
    _tick?.cancel();
    super.dispose();
  }

  List<Channel> get _channels => app.visiblePlaylist?.channels ?? const <Channel>[];

  void _onApp() {
    if (!mounted) return;
    if (!identical(_matchedFor, _channels)) _rematch();
    rebuild();
  }

  Future<void> _rematch() async {
    final channels = _channels;
    _matchedFor = channels;
    final gen = ++_gen;
    rebuild(() => _matching = true);
    try {
      final m = await matchLocalsInBackground(
        [for (final c in channels) c.name],
        [for (final c in channels) c.group],
        [for (final c in channels) c.tvgId],
      );
      if (!mounted || gen != _gen) return;
      rebuild(() => _matches = m);
    } catch (_) {
      if (gen == _gen) _matchedFor = null; // try again on the next change
    } finally {
      if (mounted && gen == _gen) rebuild(() => _matching = false);
    }
  }

  /// A station's channels, favorites first, then playlist order.
  List<Channel> _stationChannels(int station) {
    final m = _matches;
    final cs = _matchedFor;
    if (m == null || cs == null) return const [];
    final list = [
      for (final i in m.stations[station])
        if (i < cs.length) cs[i]
    ];
    final favs = list.where(app.isFavorite).toList();
    return [...favs, ...list.where((c) => !app.isFavorite(c))];
  }

  void _play(List<Channel> list, int j) {
    final ch = list[j];
    final why = !app.vpnUp
        ? 'VPN is down — playback blocked'
        : !Gateway.isRoutable(ch.url)
            ? "This channel's link can't be played"
            : null;
    if (why != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(why)));
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(channels: list, startIndex: j)));
  }

  Future<void> _pickCities() async {
    final picked = List.of(app.settings.localCities);
    var radius = app.settings.localRadius;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Local cities'),
          content: SizedBox(
            width: 640,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Pick one or more cities.'),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (k, c) in kLocalCities.indexed)
                        FilterChip(
                          autofocus: k == 0,
                          label: Text(c.name),
                          selected: picked.contains(c.id),
                          onSelected: (on) => setD(() => on ? picked.add(c.id) : picked.remove(c.id)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  const Text('Stations within'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final r in kLocalRadii) ChoiceChip(label: Text('$r miles'), selected: radius == r, onSelected: (_) => setD(() => radius = r)),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Done')),
          ],
        ),
      ),
    );
    if (ok == true) await app.setLocalStations(cities: picked, radius: radius);
  }

  void _allChannels(String title, List<Channel> list) {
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
                child: Text(title, style: Theme.of(ctx).textTheme.titleLarge),
              ),
              for (var j = 0; j < list.length; j++)
                ListTile(
                  autofocus: j == 0,
                  leading: Icon(app.isFavorite(list[j]) ? Icons.star : Icons.play_arrow),
                  title: Text(list[j].name),
                  subtitle: list[j].group.isEmpty ? null : Text(list[j].group),
                  onTap: () {
                    Navigator.pop(ctx);
                    _play(list, j);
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
    final cityIds = app.settings.localCities;
    final radius = app.settings.localRadius;
    final pad = Device.isTv ? 28.0 : 16.0;
    final sections = stationsNear(cityIds, radius);
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    return PopScope(
      canPop: _open == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _open = null);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Local stations'),
          actions: [
            IconButton(tooltip: 'Pick cities', icon: const Icon(Icons.edit_location_alt), onPressed: _pickCities),
          ],
          bottom: _matching ? const PreferredSize(preferredSize: Size.fromHeight(2), child: LinearProgressIndicator()) : null,
        ),
        body: LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth - 2 * pad;
          final cols = w >= 1500
              ? 3
              : w >= 900
                  ? 2
                  : 1;

          if (sections.isEmpty) return _empty();

          // Found stations in display order; channel up/down in the player
          // moves between their first channels.
          final found = <(int, List<Channel>)>[];
          final perCity = <(LocalCity, List<(int, List<Channel>)>, List<LocalStation>)>[];
          for (final (city, stations) in sections) {
            final have = <(int, List<Channel>)>[];
            final missing = <LocalStation>[];
            for (final s in stations) {
              final cs = _stationChannels(s);
              if (cs.isEmpty) {
                missing.add(kLocalStations[s]);
              } else {
                have.add((s, cs));
              }
            }
            found.addAll(have);
            perCity.add((city, have, missing));
          }
          final surf = [for (final (_, cs) in found) cs.first];

          final items = <Widget Function()>[
            () => Align(
                  alignment: Alignment.centerLeft,
                  child: ActionChip(
                    // Only once matching is done: autofocus is taken once,
                    // and the first station card should get it.
                    autofocus: Device.isTv && _matches != null && found.isEmpty,
                    avatar: const Icon(Icons.location_on, size: 18),
                    label: Text('${[for (final (c, _) in sections) c.shortName].join(', ')} · within $radius miles'),
                    onPressed: _pickCities,
                  ),
                ),
          ];
          var first = true;
          for (final (city, have, missing) in perCity) {
            items.add(() => _heading(city.name, have.length));
            if (have.isEmpty) {
              items.add(() => Text(
                    _matches == null ? 'Finding your channels…' : 'None of the stations around ${city.shortName} are in your playlist.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ));
            }
            for (var r = 0; r * cols < have.length; r++) {
              final focusFirst = first && r == 0 && Device.isTv;
              items.add(() => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var k = 0; k < cols; k++) ...[
                          if (k > 0) const SizedBox(width: 12),
                          Expanded(
                            child: r * cols + k < have.length
                                ? () {
                                    final (s, cs) = have[r * cols + k];
                                    final station = kLocalStations[s];
                                    return _StationCard(
                                      station: station,
                                      channels: cs,
                                      now: app.epg?.nowNext(cs.first, nowSec).$1,
                                      nowSec: nowSec,
                                      autofocus: focusFirst && k == 0,
                                      open: _open == station.id,
                                      onOpen: () => setState(() => _open = station.id),
                                      onClose: () {
                                        if (_open == station.id) setState(() => _open = null);
                                      },
                                      isFavorite: app.isFavorite,
                                      onPlay: () => _play(surf, surf.indexOf(cs.first)),
                                      onChannel: (j) => _play(cs, j),
                                      onMore: () => _allChannels('Watch ${station.label}', cs),
                                    );
                                  }()
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ],
                    ),
                  ));
            }
            if (have.isNotEmpty) first = false;
            if (_matches != null && missing.isNotEmpty) {
              items.add(() => Padding(
                    padding: const EdgeInsets.fromLTRB(2, 2, 2, 4),
                    child: Text(
                      'Not in your playlist: ${missing.map((s) => s.call.isNotEmpty ? '${s.call} (${s.label})' : s.name).join(', ')}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ));
            }
            final mentioned = [
              for (final i in _matches?.mentions[city.id] ?? const <int>[])
                if (i < (_matchedFor?.length ?? 0)) _matchedFor![i]
            ];
            if (mentioned.isNotEmpty) items.add(() => _mentions(city, mentioned));
          }

          return ListView.builder(
            padding: EdgeInsets.fromLTRB(pad, 12, pad, pad),
            cacheExtent: 600,
            itemCount: items.length,
            itemBuilder: (_, i) => items[i](),
          );
        }),
      ),
    );
  }

  Widget _empty() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.location_city, size: 56),
              const SizedBox(height: 12),
              const Text('Pick the cities whose local stations you want to see.', textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.icon(
                autofocus: true,
                onPressed: _pickCities,
                icon: const Icon(Icons.add_location_alt),
                label: const Text('Pick cities'),
              ),
            ],
          ),
        ),
      );

  Widget _heading(String s, int n) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 20, 2, 10),
      child: Row(
        children: [
          Text(s.toUpperCase(), style: text.titleMedium?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.8)),
          const SizedBox(width: 8),
          Text('$n', style: text.titleMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }

  static const _maxMentions = 8;

  Widget _mentions(LocalCity city, List<Channel> list) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Other channels mentioning ${city.shortName}', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var j = 0; j < list.length && j < _maxMentions; j++)
                  ActionChip(
                    avatar: Icon(app.isFavorite(list[j]) ? Icons.star : Icons.play_arrow, size: 16),
                    label: Text(list[j].name),
                    onPressed: () => _play(list, j),
                  ),
                if (list.length > _maxMentions)
                  ActionChip(
                    label: Text('+${list.length - _maxMentions} more'),
                    onPressed: () => _allChannels('Mentioning ${city.shortName}', list),
                  ),
              ],
            ),
          ],
        ),
      );
}

class _StationCard extends StatefulWidget {
  const _StationCard({
    required this.station,
    required this.channels,
    required this.now,
    required this.nowSec,
    required this.isFavorite,
    required this.onPlay,
    required this.onChannel,
    required this.onMore,
    required this.open,
    required this.onOpen,
    required this.onClose,
    this.autofocus = false,
  });
  final LocalStation station;
  final List<Channel> channels;
  final Programme? now;
  final int nowSec;
  final bool Function(Channel) isFavorite;
  final VoidCallback onPlay, onMore;
  final void Function(int) onChannel;
  final bool autofocus;

  /// TV: the remote is inside this card's streams.
  final bool open;
  final VoidCallback onOpen, onClose;

  @override
  State<_StationCard> createState() => _StationCardState();
}

class _StationCardState extends State<_StationCard> {
  static const _maxChips = 3;

  final _cardNode = FocusNode(debugLabel: 'station card');

  /// TV, open card: one node per stream row.
  final _streamNodes = <FocusNode>[];

  FocusNode _streamNode(int j) {
    while (_streamNodes.length <= j) {
      _streamNodes.add(FocusNode(debugLabel: _streamNodes.isEmpty ? 'first stream' : 'stream ${_streamNodes.length + 1}'));
    }
    return _streamNodes[j];
  }

  /// Focuses stream [j] and scrolls it into view (requestFocus alone
  /// doesn't scroll).
  void _focusStream(int j) {
    final n = _streamNode(j)..requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = n.context;
      if (c != null && c.mounted) Scrollable.ensureVisible(c, alignment: 0.5, duration: const Duration(milliseconds: 150));
    });
  }

  /// Up/Down move through the streams themselves: the arrow keys' own
  /// geometry search jumped to the next card instead. Up on the first
  /// stream closes the card; Down on the last moves on to the next card.
  KeyEventResult _onStreamKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final i = _streamNodes.indexWhere((n) => n.hasPrimaryFocus);
    if (i < 0) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowDown && i + 1 < widget.channels.length) {
      _focusStream(i + 1);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (i > 0) {
        _focusStream(i - 1);
      } else {
        widget.onClose(); // back to the card (see didUpdateWidget)
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void didUpdateWidget(_StationCard old) {
    super.didUpdateWidget(old);
    if (widget.open && !old.open) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.open) _focusStream(0);
      });
    } else if (!widget.open && old.open) {
      // Closed with Back while a stream had the focus: back to the card.
      final f = FocusManager.instance.primaryFocus;
      if (f != null && f != _cardNode && f.context?.findAncestorStateOfType<_StationCardState>() == this) {
        _cardNode.requestFocus();
      }
    }
  }

  @override
  void dispose() {
    _cardNode.dispose();
    for (final n in _streamNodes) {
      n.dispose();
    }
    super.dispose();
  }

  void _tap() {
    // TV: arrows move card to card; select moves into the streams (one
    // stream: just play it).
    if (Device.isTv && widget.channels.length > 1) {
      widget.onOpen();
    } else {
      widget.onPlay();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.station;
    final channels = widget.channels;
    final tv = Device.isTv;
    final open = tv && widget.open;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final color = _stationColor(s);
    final sub = [
      if (s.call.isNotEmpty) s.call,
      if (s.label != s.name) s.name,
      if (s.kind == StationKind.news) 'Local news',
      if (s.kind == StationKind.sports) 'Regional sports',
    ].join(' · ');
    final p = widget.now;
    final shown = channels.length < _maxChips ? channels.length : _maxChips;

    // Open on the TV: every stream, one per row, walked with Up/Down.
    final Widget chips = open
        ? Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onStreamKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var j = 0; j < channels.length; j++)
                  _StreamRow(
                    focusNode: _streamNode(j),
                    label: channels[j].name,
                    group: channels[j].group,
                    star: widget.isFavorite(channels[j]),
                    onTap: () => widget.onChannel(j),
                  ),
              ],
            ),
          )
        : Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var j = 0; j < shown; j++)
                _ChannelChip(label: channels[j].name, star: widget.isFavorite(channels[j]), onTap: () => widget.onChannel(j)),
              if (channels.length > shown) _ChannelChip(label: '+${channels.length - shown} more', onTap: widget.onMore),
            ],
          );

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      // Moving off an open card closes it.
      onFocusChange: (has) {
        if (!has && widget.open) widget.onClose();
      },
      child: Material(
        color: open ? scheme.secondaryContainer : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: _cardNode,
          autofocus: widget.autofocus,
          onTap: _tap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(10)),
                  child: s.dial > 0
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('${s.dial}', style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800, height: 1)),
                            if (s.network.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  s.network == 'MyNetworkTV' ? 'MyNet' : s.network,
                                  maxLines: 1,
                                  overflow: TextOverflow.fade,
                                  softWrap: false,
                                  style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w700),
                                ),
                              ),
                          ],
                        )
                      : Icon(s.kind == StationKind.sports ? Icons.sports : Icons.newspaper, color: Colors.white, size: 28),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      if (sub.isNotEmpty)
                        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 6),
                      if (p != null) ...[
                        Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Text(timeRange(p), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                            const SizedBox(width: 8),
                            Expanded(child: LinearProgressIndicator(value: p.progress(widget.nowSec), minHeight: 3)),
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],
                      // TV: the arrows skip the streams until the card is opened.
                      if (tv && !open) ExcludeFocus(child: chips) else chips,
                      if (tv && !open && channels.length > 1)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Select to pick one of ${channels.length} streams',
                            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                    ],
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

/// TV, open card: one stream per row.
class _StreamRow extends StatelessWidget {
  const _StreamRow({required this.focusNode, required this.label, required this.group, required this.star, required this.onTap});
  final FocusNode focusNode;
  final String label, group;
  final bool star;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: focusNode,
          focusColor: scheme.primary.withOpacity(0.35),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Icon(star ? Icons.star : Icons.play_arrow, size: 18, color: star ? Colors.amber : null),
                const SizedBox(width: 8),
                Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium)),
                if (group.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(group,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChannelChip extends StatelessWidget {
  const _ChannelChip({required this.label, required this.onTap, this.star = false});
  final String label;
  final VoidCallback onTap;
  final bool star;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(star ? Icons.star : Icons.play_arrow, size: 15, color: star ? Colors.amber : null),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
