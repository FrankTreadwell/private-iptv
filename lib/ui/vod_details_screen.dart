import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/epg.dart' show redactUrl;
import '../core/tmdb.dart';
import '../core/vod.dart';
import '../core/vod_languages.dart';
import '../core/vod_library.dart';
import '../core/watch_history.dart';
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
  bool _pickedSeason = false;

  /// Every copy has answered, so no episodes are missing.
  bool _complete = false;
  final _history = WatchHistory.instance;
  List<VodEpisode> get _episodes => [for (final s in _seasons.values) ...s];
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
    setState(() {
      _error = null;
      _complete = false;
    });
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
    setState(() {
      if (error != null && (_movie || _seasons.isEmpty)) _error = redactUrl('$error');
      _complete = true;
      // Start at the season somebody is in.
      if (!_movie && !_pickedSeason) _season = _history.upNext(it, _episodes)?.season ?? _season;
    });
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

  /// [start]: null to go on where it was left, zero for the beginning.
  void _playEpisode(VodEpisode e, {Duration? start}) => _play(VodPlayable.episode(it, e,
      original: _original,
      start: start ?? _history.episode(it, e.season, e.number)?.position,
      // Copies that are still loading may add some.
      episodes: () => _episodes));

  void _play(VodPlayable what) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => VodPlayerScreen(what: what)));

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(it.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
        body: ListenableBuilder(
          listenable: Listenable.merge([app, _history]),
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
                SliverList.builder(itemCount: episodes.length, itemBuilder: (_, i) => _episode(episodes[i])),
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
        _actions(canPlay, ext),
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

  Widget _actions(bool canPlay, String ext) {
    final fav = _history.isFavorite(it);
    final up = _movie || !_complete ? null : _history.upNext(it, _episodes);
    final mark = _movie ? _history.movie(it) : (up == null ? null : _history.episode(it, up.season, up.number));
    final resume = mark != null && mark.started ? mark.position : null;
    final VoidCallback? play, restart;
    if (_movie) {
      void go(Duration? start) => _play(VodPlayable.movie(it, ext, copy: _copy, original: _original, start: start));
      play = canPlay ? () => go(resume) : null;
      restart = canPlay ? () => go(null) : null;
    } else {
      final can = up != null && app.vpnUp && !_stale;
      play = can ? () => _playEpisode(up) : null;
      restart = can ? () => _playEpisode(up, start: Duration.zero) : null;
    }
    final what = up == null ? '' : ' ${up.code}';
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (_movie || up != null)
          FilledButton.icon(
            key: const ValueKey('play'),
            autofocus: true,
            onPressed: play,
            icon: const Icon(Icons.play_arrow),
            label: Text(resume == null ? 'Play$what' : 'Resume$what at ${clock(resume)}'),
          ),
        if (resume != null)
          OutlinedButton.icon(onPressed: restart, icon: const Icon(Icons.replay), label: const Text('Start over')),
        OutlinedButton.icon(
          key: const ValueKey('favorite'),
          onPressed: () => _history.toggleFavorite(it),
          icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? Colors.amber : null),
          label: Text(fav ? 'In favorites' : 'Add to favorites'),
        ),
        if (_movie)
          OutlinedButton.icon(
            key: const ValueKey('watched'),
            onPressed: () => _history.setWatched(it, !(mark?.done ?? false)),
            icon: Icon(mark?.done ?? false ? Icons.check_circle : Icons.check_circle_outline),
            label: Text(mark?.done ?? false ? 'Watched' : 'Mark as watched'),
          ),
        if (_history.inContinue(it))
          OutlinedButton.icon(
            key: const ValueKey('remove'),
            onPressed: () => _history.removeFromContinue(it),
            icon: const Icon(Icons.playlist_remove),
            label: const Text('Remove from Continue watching'),
          ),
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
                  onSelected: (_) => setState(() {
                    _season = s;
                    _pickedSeason = true;
                  }),
                ),
              ),
          ],
        ),
      );

  Widget _episode(VodEpisode e) {
    final mark = _history.episode(it, e.season, e.number);
    final done = mark?.done ?? false;
    final facts = [
      if (mark != null && mark.started) '${(mark.left.inSeconds / 60).ceil()} min left',
      if (e.plot.isNotEmpty) e.plot,
    ];
    // Beside each other, not one in the other: a remote couldn't get to the button.
    return Row(key: ValueKey(e.id), children: [Expanded(child: _tile(e, mark, facts)), _watchedButton(e, done), const SizedBox(width: 8)]);
  }

  Widget _watchedButton(VodEpisode e, bool done) => IconButton(
        tooltip: done ? 'Watched' : 'Mark as watched',
        icon: Icon(done ? Icons.check_circle : Icons.check_circle_outline, color: done ? Theme.of(context).colorScheme.primary : null),
        onPressed: () => _history.setWatched(it, !done, episode: e, next: VodEpisode.after(_episodes, e.season, e.number)),
      );

  Widget _tile(VodEpisode e, WatchMark? mark, List<String> facts) {
    return ListTile(
      enabled: app.vpnUp && !_stale,
      leading: SizedBox(width: 32, child: Center(child: Text('${e.number}', style: Theme.of(context).textTheme.titleMedium))),
      title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: facts.isEmpty
          ? null
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(facts.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
              if (mark != null && mark.started)
                Padding(padding: const EdgeInsets.only(top: 4), child: LinearProgressIndicator(value: mark.fraction, minHeight: 3)),
            ]),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (_otherCopyOf(e)?.quality case final q? when q.short != _copy.quality?.short)
          Padding(padding: const EdgeInsets.only(right: 8), child: Text(q.short)),
        e.duration == null ? const Icon(Icons.play_arrow) : Text('${e.duration!.inMinutes} min'),
      ]),
      onTap: () => _playEpisode(e),
    );
  }
}
