import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/epg.dart' show redactUrl;
import '../core/vod.dart';
import '../core/vod_library.dart';
import 'vod_player_screen.dart';
import 'vod_screen.dart';

/// A movie (plot and Play) or a show (plus its seasons and episodes).
class VodDetailsScreen extends StatefulWidget {
  const VodDetailsScreen({super.key, required this.item});
  final VodItem item;

  @override
  State<VodDetailsScreen> createState() => _VodDetailsScreenState();
}

class _VodDetailsScreenState extends State<VodDetailsScreen> {
  final app = AppController.instance;
  VodItem get it => widget.item;
  bool get _movie => it.kind == VodKind.movie;
  VodDetails? _d;
  String? _error;
  int? _season;
  final _provider = VodLibrary.instance.provider;
  bool get _stale => VodLibrary.instance.provider != _provider;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final d = await VodLibrary.instance.details(it);
      if (!mounted) return;
      setState(() {
        _d = d;
        _season = d.seasons.keys.firstOrNull;
      });
    } catch (e) {
      if (mounted) setState(() => _error = redactUrl('$e'));
    }
  }

  void _play(VodPlayable what) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => VodPlayerScreen(what: what)));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
        body: ListenableBuilder(
          listenable: app,
          builder: (context, _) => LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth >= 700;
            final poster = SizedBox(
              width: wide ? 220 : 120,
              child: AspectRatio(
                aspectRatio: 2 / 3,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Poster(url: it.poster.isNotEmpty ? it.poster : (_d?.poster ?? ''), kind: it.kind),
                ),
              ),
            );
            final episodes = _season == null ? const <VodEpisode>[] : _d!.seasons[_season]!;
            return CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.all(16),
                  sliver: SliverToBoxAdapter(
                    child: wide
                        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [poster, const SizedBox(width: 24), Expanded(child: _info(true))])
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                poster,
                                const SizedBox(width: 16),
                                Expanded(child: _headline()),
                              ]),
                              const SizedBox(height: 16),
                              _info(false),
                            ],
                          ),
                  ),
                ),
                if (_d != null && _d!.seasons.length > 1) SliverToBoxAdapter(child: _seasons()),
                SliverList.builder(itemCount: episodes.length, itemBuilder: (_, i) => _episode(episodes[i], first: i == 0)),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            );
          }),
        ),
      );

  Widget _headline() {
    final t = Theme.of(context);
    final d = _d;
    final year = it.year > 0 ? it.year : (d?.year ?? 0);
    final rating = it.rating > 0 ? it.rating : (d?.rating ?? 0);
    final facts = [
      if (year > 0) '$year',
      if (rating > 0) '★ ${rating.toStringAsFixed(1)}',
      if (_movie && d?.duration != null) '${d!.duration!.inMinutes} min',
      if (d != null && d.seasons.isNotEmpty) '${d.seasons.length} season${d.seasons.length == 1 ? '' : 's'}',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(it.name, style: t.textTheme.headlineSmall),
        if (facts.isNotEmpty) ...[const SizedBox(height: 4), Text(facts.join('  ·  '), style: t.textTheme.titleMedium)],
        if (d != null && d.genre.isNotEmpty) ...[const SizedBox(height: 4), Text(d.genre)],
      ],
    );
  }

  Widget _info(bool headline) {
    final t = Theme.of(context);
    final d = _d;
    // The list usually has the file type; otherwise wait for the details.
    final ext = d != null && d.ext.isNotEmpty ? d.ext : it.ext;
    final canPlay = app.vpnUp && !_stale && (ext.isNotEmpty || d != null || _error != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (headline) ...[_headline(), const SizedBox(height: 16)],
        if (_movie)
          FilledButton.icon(
            autofocus: true,
            onPressed: canPlay ? () => _play(VodPlayable.movie(it, ext)) : null,
            icon: const Icon(Icons.play_arrow),
            label: const Text('Play'),
          ),
        if (_stale) const Text('The playlist was changed. Go back and pick the title again.'),
        if (!app.vpnUp) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Waiting for the VPN. Nothing plays without it.')),
        const SizedBox(height: 12),
        if (d == null && _error == null) const Center(child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator())),
        if (_error != null) ...[
          Text("Couldn't load the details: $_error", style: TextStyle(color: t.colorScheme.error)),
          const SizedBox(height: 8),
          OutlinedButton(autofocus: !_movie, onPressed: _load, child: const Text('Try again')),
        ],
        if (d != null) ...[
          if (d.plot.isNotEmpty) Text(d.plot, style: t.textTheme.bodyLarge),
          if (d.director.isNotEmpty) ...[const SizedBox(height: 8), Text('Director: ${d.director}')],
          if (d.cast.isNotEmpty) ...[const SizedBox(height: 8), Text('Cast: ${d.cast}', maxLines: 3, overflow: TextOverflow.ellipsis)],
          if (!_movie && d.seasons.isEmpty) const Text('The provider lists no episodes for this show.'),
        ],
      ],
    );
  }

  Widget _seasons() => SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final s in _d!.seasons.keys)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(s == 0 ? 'Specials' : 'Season $s'),
                  selected: s == _season,
                  onSelected: (_) => setState(() => _season = s),
                ),
              ),
          ],
        ),
      );

  Widget _episode(VodEpisode e, {required bool first}) => ListTile(
        key: ValueKey(e.id),
        autofocus: first,
        enabled: app.vpnUp && !_stale,
        leading: SizedBox(width: 32, child: Center(child: Text('${e.number}', style: Theme.of(context).textTheme.titleMedium))),
        title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: e.plot.isEmpty ? null : Text(e.plot, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: e.duration == null ? const Icon(Icons.play_arrow) : Text('${e.duration!.inMinutes} min'),
        onTap: () => _play(VodPlayable.episode(it, e)),
      );
}
