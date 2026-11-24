import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/epg.dart';
import '../core/guide_finder.dart';
import '../core/m3u.dart';
import '../core/settings_store.dart';
import '../core/vpn_core.dart';

/// Guide sources the finder can search: the user's own first, then the
/// public ones. Channel lists are cached for the app session.
class _Source {
  const _Source(this.label, this.url, this.note, {this.searchOnly = false});
  final String label, url, note;
  final bool searchOnly;
}

final _channelCache = <String, Future<List<GuideChannel>>>{};

Future<List<GuideChannel>> _channelsOf(String url) {
  final f = _channelCache[url] ??= VpnCore.guideChannels(url);
  f.catchError((_) {
    _channelCache.remove(url); // retry next time
    return <GuideChannel>[];
  });
  return f;
}

List<_Source> _sources(AppController app) => [
      for (final u in app.epgUrls) _Source('Your guide', u, redactUrl(u)),
      for (final g in publicGuides) _Source(g.label, g.url, g.note, searchOnly: g.searchOnly),
    ];

/// Finds guide data for favorite channels that have none: automatically
/// (confident matches only) or by picking the channel from a guide source.
class FavoritesGuideScreen extends StatefulWidget {
  const FavoritesGuideScreen({super.key});

  @override
  State<FavoritesGuideScreen> createState() => _FavoritesGuideScreenState();
}

class _FavoritesGuideScreenState extends State<FavoritesGuideScreen> {
  final app = AppController.instance;
  String? _autoStatus;
  bool _autoRunning = false;

  bool _hasGuide(Channel c) => app.epg?.forChannel(c).isNotEmpty ?? false;

  Future<void> _autoFind() async {
    final missing = [
      for (final c in app.favoriteChannels)
        if (!_hasGuide(c) && !app.settings.guideMaps.containsKey(c.favKey)) c,
    ];
    if (missing.isEmpty) {
      setState(() => _autoStatus = 'Every favorite already has a guide or a pinned guide channel.');
      return;
    }
    setState(() => _autoRunning = true);
    final found = <Channel, GuideMapping>{};
    final failed = <String>[];
    for (final g in publicGuides) {
      if (g.searchOnly) continue; // only for correcting one channel by hand
      final todo = missing.where((c) => !found.containsKey(c)).toList();
      if (todo.isEmpty) break;
      setState(() => _autoStatus = 'Searching ${g.label}… (${found.length} found so far)');
      try {
        final chans = await _channelsOf(g.url);
        for (final c in todo) {
          final m = confidentMatch(c.name, chans);
          if (m != null) found[c] = GuideMapping(url: g.url, id: m.id, name: '${m.label} · ${g.label}');
        }
      } catch (e) {
        failed.add(g.label);
      }
      if (!mounted) return;
    }
    if (found.isNotEmpty) await app.setGuideMappings(found);
    if (!mounted) return;
    setState(() {
      _autoRunning = false;
      _autoStatus = 'Found a guide for ${found.length} of ${missing.length} favorites without one.'
          '${found.length < missing.length ? ' Tap the rest to pick a match by hand.' : ''}'
          '${failed.isNotEmpty ? '\nCould not download: ${failed.join(', ')}.' : ''}';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Guide for favorites')),
      body: ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final favs = app.favoriteChannels;
          if (favs.isEmpty) {
            return const Center(child: Text('No favorites yet. Star channels in the channel list or the player first.'));
          }
          final missing = favs.where((c) => !_hasGuide(c)).length;
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 12),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'For favorites your provider has no guide for, the app can look the channel up in free public '
                  'guides (Pluto TV, Samsung TV Plus, Plex, PBS, US networks and local stations). '
                  'They are downloaded through the VPN and used only for these channels. '
                  'To fix the guide of any channel, long-press or right-click its name in the TV guide.',
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Row(
                  children: [
                    FilledButton.icon(
                      onPressed: _autoRunning || !app.vpnUp ? null : _autoFind,
                      icon: _autoRunning
                          ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.auto_fix_high),
                      label: const Text('Find automatically'),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text('$missing of ${favs.length} favorites have no guide data')),
                  ],
                ),
              ),
              if (_autoStatus != null) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 0), child: Text(_autoStatus!)),
              if (app.epgLoading) const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 0), child: LinearProgressIndicator()),
              const Divider(height: 24),
              for (final c in favs) _row(c, theme),
            ],
          );
        },
      ),
    );
  }

  Widget _row(Channel c, ThemeData theme) {
    final ok = _hasGuide(c);
    final pin = app.settings.guideMaps[c.favKey];
    final subtitle = [
      ok ? 'Guide OK' : (app.epgLoading ? 'Loading guide…' : 'No guide data'),
      if (pin != null) 'Pinned: ${pin.name}',
    ].join(' · ');
    return ListTile(
      leading: Icon(ok ? Icons.check_circle : Icons.help_outline, color: ok ? Colors.green : theme.colorScheme.error),
      title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.search),
      onTap: app.vpnUp ? () => openGuideCorrection(context, c) : null,
    );
  }
}

/// Opens the guide correction for [c] (PC admin only).
void openGuideCorrection(BuildContext context, Channel c) {
  if (!AppController.instance.canManage) return;
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => GuideCorrectionScreen(channel: c)));
}

/// Corrects the guide of one channel (favorite or not): shows what the guide
/// has for it now and lets the user pick the right channel from any source,
/// including the huge search-only one, or go back to automatic matching.
class GuideCorrectionScreen extends StatefulWidget {
  const GuideCorrectionScreen({super.key, required this.channel});
  final Channel channel;

  @override
  State<GuideCorrectionScreen> createState() => _GuideCorrectionScreenState();
}

class _GuideCorrectionScreenState extends State<GuideCorrectionScreen> {
  final app = AppController.instance;
  late final List<_Source> _all = _sources(app);
  late _Source _src = _initialSource();
  late final _query = TextEditingController();
  Future<List<GuideChannel>>? _load;
  Timer? _debounce;
  String _appliedQuery = '';
  (List<GuideChannel>, String, List<(GuideChannel, double)>)? _ranked;

  /// The pinned source, else the all-countries one (the widest search).
  _Source _initialSource() {
    final pin = app.settings.guideMaps[widget.channel.favKey];
    return _all.firstWhere((s) => s.url == pin?.url,
        orElse: () => _all.firstWhere((s) => s.searchOnly,
            orElse: () => _all.firstWhere((s) => s.label != 'Your guide', orElse: () => _all.first)));
  }

  /// Ranking 28,000 channels is too slow for every rebuild: cache it per
  /// (channel list, query).
  List<(GuideChannel, double)> _rank(List<GuideChannel> chans) {
    final r = _ranked;
    if (r != null && identical(r.$1, chans) && r.$2 == _appliedQuery) return r.$3;
    final out = rankGuideChannels(widget.channel.name, chans, query: _appliedQuery);
    _ranked = (chans, _appliedQuery, out);
    return out;
  }

  void _onQuery(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _appliedQuery = q);
    });
  }

  @override
  void initState() {
    super.initState();
    _load = _channelsOf(_src.url);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _setSource(_Source s) => setState(() {
        _src = s;
        _load = _channelsOf(s.url);
      });

  Future<void> _pick(GuideChannel g) async {
    final label = _src.label == 'Your guide' ? 'your guide' : _src.label;
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final big = _src.searchOnly && !app.epgUrls.contains(_src.url);
    final name = cleanChannelName(widget.channel.name);
    // setGuideMapping waits for the guide reload; don't keep the user here.
    final done = app.setGuideMapping(widget.channel, GuideMapping(url: _src.url, id: g.id, name: '${g.label} · $label'));
    nav.pop();
    messenger.showSnackBar(SnackBar(
      content: Text(big
          ? 'Guide for $name set to ${g.label}. Reading it from the big guide can take a minute or two the first time.'
          : 'Guide for $name set to ${g.label}.'),
    ));
    await done;
  }

  /// What the loaded guide currently shows for this channel.
  Widget _current(ThemeData theme) {
    final pin = app.settings.guideMaps[widget.channel.favKey];
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final (cur, next) = app.epg?.nowNext(widget.channel, now) ?? (null, null);
    final shows = [
      if (cur != null) 'Now: ${cur.title.isEmpty ? '(untitled)' : cur.title}',
      if (next != null) 'Next: ${next.title.isEmpty ? '(untitled)' : next.title} ${hhmm(next.startTime)}',
    ].join('  ·  ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(pin != null ? 'Guide pinned to ${pin.name}' : 'Guide matched automatically', style: theme.textTheme.titleSmall),
          Text(
            app.epgLoading
                ? 'Loading guide…'
                : shows.isEmpty
                    ? 'No guide data for this channel right now.'
                    : shows,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text('Wrong or missing? Pick the right channel below.', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pin = app.settings.guideMaps[widget.channel.favKey];
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(cleanChannelName(widget.channel.name), overflow: TextOverflow.ellipsis),
        actions: [
          if (pin != null)
            TextButton.icon(
              onPressed: () async {
                final nav = Navigator.of(context);
                await app.setGuideMapping(widget.channel, null);
                nav.pop();
              },
              icon: const Icon(Icons.link_off),
              label: const Text('Use automatic'),
            ),
        ],
      ),
      body: Column(
        children: [
          ListenableBuilder(listenable: app, builder: (context, _) => _current(theme)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: DropdownButtonFormField<_Source>(
              initialValue: _src,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Guide source', border: OutlineInputBorder()),
              items: [
                for (final s in _all) DropdownMenuItem(value: s, child: Text('${s.label} — ${s.note}', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (s) => s == null ? null : _setSource(s),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              controller: _query,
              onChanged: _onQuery,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search this guide (leave empty for best matches)',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<GuideChannel>>(
              future: _load,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return Center(
                    child: Text(_src.searchOnly
                        ? 'Downloading the channel list through the VPN (a few MB of the ~200 MB file)…'
                        : 'Downloading channel list through the VPN…'),
                  );
                }
                if (snap.hasError) {
                  return Center(child: Text('Could not load this guide: ${snap.error}', textAlign: TextAlign.center));
                }
                final ranked = _rank(snap.data!);
                if (ranked.isEmpty) {
                  return Center(
                    child: Text(_appliedQuery.isEmpty
                        ? 'No similar channels in ${_src.label}. Try another source or search by name.'
                        : 'Nothing matches "$_appliedQuery".'),
                  );
                }
                return ListView.builder(
                  itemCount: ranked.length,
                  itemExtent: 64,
                  itemBuilder: (context, i) {
                    final (g, score) = ranked[i];
                    final pinned = pin != null && pin.url == _src.url && pin.id.toLowerCase() == g.id.toLowerCase();
                    return ListTile(
                      leading: pinned ? const Icon(Icons.push_pin, color: Colors.amber) : null,
                      title: Text(g.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        [
                          if (g.names.length > 1) g.names.skip(1).take(2).join(' · '),
                          g.id,
                          if (score > 0) '${(score * 100).round()}% match'
                        ].join('  ·  '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => _pick(g),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
