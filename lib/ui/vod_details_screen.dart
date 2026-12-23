import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/epg.dart' show redactUrl;
import '../core/tmdb.dart';
import '../core/vod.dart';
import '../core/vod_languages.dart';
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

  /// The copy to play (4K if there is one), and what was loaded per copy.
  late VodItem _copy = it.versions.firstOrNull ?? it;
  final _loaded = <String, VodDetails>{};
  int _loads = 0;
  bool get _movie => it.kind == VodKind.movie;
  VodDetails? _d;
  String? _error;
  Map<int, List<VodEpisode>> _seasons = const {};
  int? _season;
  final _provider = VodLibrary.instance.provider;
  bool get _stale => VodLibrary.instance.provider != _provider;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// The chosen copy first. A show also needs its other copies, for the
  /// episodes the chosen one lacks.
  Future<void> _load() async {
    final load = ++_loads;
    setState(() => _error = null);
    final copies = [_copy, if (!_movie) for (final v in it.versions) if (v.id != _copy.id) v];
    Object? error;
    for (final c in copies) {
      if (_loaded[c.id] == null) {
        try {
          _loaded[c.id] = await VodLibrary.instance.details(c);
        } catch (e) {
          error ??= e;
        }
        if (!mounted || load != _loads) return;
      }
      _show(copies);
    }
    if (error != null && (_movie || _seasons.isEmpty)) setState(() => _error = redactUrl('$error'));
  }

  void _show(List<VodItem> copies) => setState(() {
        final have = [for (final c in copies) _loaded[c.id]].nonNulls.toList();
        _d = have.where((d) => d.plot.isNotEmpty).firstOrNull ?? have.firstOrNull;
        _seasons = VodDetails.joinSeasons(have);
        if (!_seasons.containsKey(_season)) _season = _seasons.keys.firstOrNull;
      });

  void _choose(VodItem copy) {
    setState(() => _copy = copy);
    _load();
  }

  /// Which copy an episode comes from, if not the chosen one.
  VodItem? _otherCopyOf(VodEpisode e) =>
      it.versions.where((v) => v.id != _copy.id && (_loaded[v.id]?.seasons[e.season]?.contains(e) ?? false)).firstOrNull;

  /// The language it was made in, as far as known: TMDB says for movies, the
  /// country in a copy's name for shows.
  String get _original => _movie
      ? TmdbGenres.instance.known[it.tmdb]?.language ?? ''
      : [it, ...it.versions].map((v) => VodLanguages.spokenIn(v.name)).firstWhere((l) => l.isNotEmpty, orElse: () => '');

  void _play(VodPlayable what) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => VodPlayerScreen(what: what)));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(it.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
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
            final episodes = _seasons[_season] ?? const <VodEpisode>[];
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
                if (_seasons.length > 1) SliverToBoxAdapter(child: _seasonChips()),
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
      if (_seasons.isNotEmpty) '${_seasons.length} season${_seasons.length == 1 ? '' : 's'}',
      if (it.versions.isEmpty && it.quality != null) it.quality!.label,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(it.title, style: t.textTheme.headlineSmall),
        if (facts.isNotEmpty) ...[const SizedBox(height: 4), Text(facts.join('  ·  '), style: t.textTheme.titleMedium)],
        if (d != null && d.genre.isNotEmpty) ...[const SizedBox(height: 4), Text(d.genre)],
      ],
    );
  }

  Widget _info(bool headline) {
    final t = Theme.of(context);
    final d = _d;
    // The list usually has the file type; otherwise wait for the details.
    final copy = _loaded[_copy.id];
    final ext = copy != null && copy.ext.isNotEmpty ? copy.ext : _copy.ext;
    final canPlay = app.vpnUp && !_stale && (ext.isNotEmpty || copy != null || _error != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (headline) ...[_headline(), const SizedBox(height: 16)],
        if (_movie)
          FilledButton.icon(
            autofocus: true,
            onPressed: canPlay ? () => _play(VodPlayable.movie(it, ext, copy: _copy, original: _original)) : null,
            icon: const Icon(Icons.play_arrow),
            label: const Text('Play'),
          ),
        if (it.versions.isNotEmpty) ...[const SizedBox(height: 12), _versions()],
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
          if (!_movie && _seasons.isEmpty && it.versions.every((v) => _loaded[v.id] != null)) const Text('The provider lists no episodes for this show.'),
        ],
      ],
    );
  }

  Widget _versions() => Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final v in it.versions)
            ChoiceChip(label: Text(v.quality!.label), selected: v.id == _copy.id, onSelected: (_) => _choose(v)),
        ],
      );

  Widget _seasonChips() => SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          children: [
            for (final s in _seasons.keys)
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
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (_otherCopyOf(e)?.quality case final q? when q.short != _copy.quality?.short)
            Padding(padding: const EdgeInsets.only(right: 8), child: Text(q.short)),
          e.duration == null ? const Icon(Icons.play_arrow) : Text('${e.duration!.inMinutes} min'),
        ]),
        onTap: () => _play(VodPlayable.episode(it, e, original: _original)),
      );
}
