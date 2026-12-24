import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import '../core/gateway.dart';
import '../core/vod.dart';
import '../core/vod_genres.dart';
import '../core/vod_languages.dart';
import '../core/vod_library.dart';
import 'route_rebuild.dart';
import 'search_box.dart';
import 'vod_details_screen.dart';
import 'vpn_badge.dart';

/// The Movies or TV Shows section: categories, a poster grid and a search
/// over every title of that kind.
class VodScreen extends StatefulWidget {
  const VodScreen({super.key, required this.kind, required this.active, required this.onLeave});
  final VodKind kind;

  /// False while another section is showing.
  final bool active;

  /// Back with nothing left to undo here (goes to Live TV).
  final VoidCallback onLeave;

  @override
  State<VodScreen> createState() => _VodScreenState();
}

const _recent = -1, _all = -2, _languages = -3, _headingItalian = -4, _headingOther = -5;

// Genres are -100, -101, …; 0 and up are the provider's categories.
int _ofGenre(VodGenre g) => -100 - g.index;
VodGenre? _genreOf(int c) => c <= -100 ? VodGenre.values[-100 - c] : null;

class _VodScreenState extends State<VodScreen> with RebuildWhenVisible {
  final app = AppController.instance;
  final lib = VodLibrary.instance;
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'vod search');
  final _first = FocusNode(debugLabel: 'first poster');
  final _sortButton = FocusNode(debugLabel: 'sort');
  final _updates = FocusNode(debugLabel: 'show updates');
  final _grid = FocusNode(debugLabel: 'posters', canRequestFocus: false, skipTraversal: true);
  final _scroll = ScrollController();
  Timer? _debounce;
  String _query = '';
  int _category = _recent;
  VodSort _sort = VodSort.released;
  VodCatalog? _shownFrom;
  List<VodItem> _items = const [];

  @override
  void initState() {
    super.initState();
    app.addListener(_onChange);
    lib.addListener(_onChange);
    _refilter();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensure());
  }

  @override
  void didUpdateWidget(VodScreen old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) WidgetsBinding.instance.addPostFrameCallback((_) => _ensure());
  }

  @override
  void dispose() {
    app.removeListener(_onChange);
    lib.removeListener(_onChange);
    _debounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _first.dispose();
    _sortButton.dispose();
    _updates.dispose();
    _grid.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _ensure() {
    if (mounted && widget.active) unawaited(lib.ensure(widget.kind));
  }

  void _onChange() {
    if (!mounted) return;
    final now = lib.catalog(widget.kind);
    if (!identical(now, _shownFrom) && (now == null || _shownFrom == null || !_inUse)) _refilter();
    _ensure();
    if (widget.active) rebuild();
  }

  /// Somebody is among the posters: an updated list would move them. It shows
  /// with the next category, search or sort, or with the button that offers it.
  bool get _inUse => !isOnTop || _grid.hasFocus || _scroll.hasClients && _scroll.offset > 0;

  void _showNew() {
    if (!mounted) return;
    setState(_refilter);
    _toTop();
  }

  Future<void> _reload() async {
    await lib.reload(widget.kind);
    _showNew();
  }

  /// Search covers all titles, whatever category is selected.
  void _refilter() {
    final cat = lib.catalog(widget.kind);
    if (!identical(cat, _shownFrom)) {
      // Reloaded: the categories may have moved.
      if (_category >= 0) {
        _category = cat?.categories.indexOf(_shownFrom?.categories[_category] ?? '') ?? -1;
        if (_category < 0) _category = _recent;
      }
      _shownFrom = cat;
    }
    if (cat == null) {
      _items = const [];
      return;
    }
    if (_category == _recent && cat.recent.isEmpty) _category = _all;
    if (_genreOf(_category) case final g? when cat.inGenre(g).isEmpty) _category = _all;
    _items = _query.isNotEmpty
        ? cat.search(_query)
        : _sortable
            ? _sort.apply(_titles(cat, _category))
            : cat.recent;
  }

  /// Recently added has its own order, and a search shows the best matches first.
  bool get _sortable => _query.isEmpty && _category != _recent;

  Future<void> _pickSort() async {
    final s = await showDialog<VodSort>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Sort by'),
        children: [
          for (final s in VodSort.values)
            ListTile(
              autofocus: s == _sort,
              leading: Icon(s == _sort ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text(s.label),
              onTap: () => Navigator.pop(ctx, s),
            ),
        ],
      ),
    );
    if (s == null || !mounted) return;
    setState(() {
      _sort = s;
      _refilter();
    });
    _toTop();
  }

  static List<VodItem> _titles(VodCatalog cat, int c) =>
      switch (c) { _recent => cat.recent, _all => cat.items, _ => _genreOf(c) != null ? cat.inGenre(_genreOf(c)!) : cat.inCategory(c) };

  void _toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      setState(() {
        _query = v.trim();
        _refilter();
      });
      _toTop();
    });
  }

  void _setCategory(int c) {
    if (c == _languages) {
      unawaited(lib.setAllLanguages(!lib.allLanguages, widget.kind));
      return;
    }
    _search.clear();
    _debounce?.cancel();
    setState(() {
      _query = '';
      _category = c;
      _refilter();
    });
    _toTop();
  }

  void _focusResults() {
    if (_first.context != null) {
      _first.requestFocus();
    } else {
      _searchFocus.unfocus();
    }
  }

  /// Remote: Up from the top row goes to the buttons above. They are at the right
  /// edge, so from most posters Up would skip it and land in the search box.
  KeyEventResult _onGridKey(FocusNode _, KeyEvent e) {
    final now = FocusManager.instance.primaryFocus;
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.arrowUp || now == null || _first.context == null) {
      return KeyEventResult.ignored;
    }
    final button = [_updates, _sortButton].where((n) => n.context != null).firstOrNull;
    if (button == null || (now.rect.top - _first.rect.top).abs() > 1) return KeyEventResult.ignored;
    button.requestFocus();
    return KeyEventResult.handled;
  }

  void _onBack() {
    if (_searchFocus.hasFocus && _first.context != null) {
      _focusResults();
    } else if (_query.isNotEmpty || _search.text.isNotEmpty) {
      _setCategory(_category);
    } else {
      widget.onLeave();
    }
  }

  void _open(VodItem it) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => VodDetailsScreen(item: it)));

  String _nameOf(VodCatalog cat, int c) =>
      switch (c) { _recent => 'Recently added', _all => 'All ${widget.kind.noun}', _ => _genreOf(c)?.label ?? cat.categories[c] };

  Widget _categories(VodCatalog cat, ValueChanged<int> onSelect) {
    final special = [if (cat.recent.isNotEmpty) _recent, _all, _languages];
    final genres = cat.genres;
    final italian = [for (final c in cat.listed) if (VodLanguages.isItalian(cat.categories[c])) c];
    final others = [for (final c in cat.listed) if (!VodLanguages.isItalian(cat.categories[c])) c];
    final rows = [
      ...special,
      for (final g in genres) _ofGenre(g),
      if (genres.isNotEmpty && italian.isNotEmpty) _headingItalian,
      ...italian,
      if (genres.isNotEmpty && others.isNotEmpty) _headingOther,
      ...others,
    ];
    return ListView.builder(
      itemCount: rows.length,
      itemExtent: 44,
      itemBuilder: (_, i) {
        final c = rows[i];
        if (c == _headingItalian || c == _headingOther) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
            child: Text(c == _headingItalian ? 'Italian' : 'Other languages',
                style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary)),
          );
        }
        if (c == _languages) {
          return ListTile(
            dense: true,
            leading: const Icon(Icons.language, size: 20),
            horizontalTitleGap: 8,
            title: Text(lib.allLanguages ? 'English, Italian & anime only' : 'Show all languages', maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => onSelect(c),
          );
        }
        return ListTile(
          dense: true,
          selected: _query.isEmpty && c == _category,
          title: Text(
            _nameOf(cat, c),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: c == _recent ? null : Text('${_titles(cat, c).length}'),
          onTap: () => onSelect(c),
        );
      },
    );
  }

  void _categorySheet(VodCatalog cat) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => _categories(cat, (c) {
          Navigator.pop(ctx);
          _setCategory(c);
        }),
      );

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 900;
    final cat = _shownFrom;
    final loading = lib.loading(widget.kind);
    return PopScope(
      canPop: !Platform.isAndroid,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && widget.active) _onBack();
      },
      child: Scaffold(
        appBar: AppBar(
          title: SearchBox(
            controller: _search,
            focusNode: _searchFocus,
            hint: cat == null ? 'Search ${widget.kind.noun}' : 'Search ${cat.items.length} ${widget.kind.noun}',
            onChanged: _onSearch,
            onDone: _focusResults,
          ),
          actions: [
            if (!wide && cat != null) IconButton(tooltip: 'Categories', icon: const Icon(Icons.filter_list), onPressed: () => _categorySheet(cat)),
            IconButton(
              tooltip: 'Reload ${widget.kind.noun}',
              icon: const Icon(Icons.refresh),
              onPressed: app.vpnUp && !app.busy && !loading ? _reload : null,
            ),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: VpnBadge(compact: width < 700)),
          ],
        ),
        body: Column(
          children: [
            if (loading && cat != null) const LinearProgressIndicator(),
            Expanded(
              child: cat == null
                  ? _empty(loading)
                  : Row(
                      children: [
                        if (wide) SizedBox(width: 260, child: _categories(cat, _setCategory)),
                        if (wide) const VerticalDivider(width: 1),
                        Expanded(child: _results(cat)),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _empty(bool loading) {
    final err = lib.error(widget.kind);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (lib.reading(widget.kind))
              const CircularProgressIndicator()
            else if (loading) ...[
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text('Loading ${widget.kind.noun} through the VPN…\nBig libraries can take a minute.', textAlign: TextAlign.center),
            ] else if (!app.vpnUp)
              const Text('Waiting for the VPN. Nothing loads without it.')
            else if (err != null) ...[
              Text("Couldn't load the ${widget.kind.noun}: $err", textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: app.busy ? null : () => lib.reload(widget.kind), child: const Text('Try again')),
            ] else
              const CircularProgressIndicator(),
          ],
        ),
      ),
    );
  }

  Widget _results(VodCatalog cat) {
    final heading = _query.isEmpty ? _nameOf(cat, _category) : '${_items.length} found';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(children: [
            Expanded(child: Text(heading, style: Theme.of(context).textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
            if (!identical(cat, lib.catalog(widget.kind)))
              TextButton.icon(
                  focusNode: _updates,
                  onPressed: () {
                    _showNew();
                    // The button goes away; a remote needs to be somewhere.
                    if (Device.isTv) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _focusResults() : null);
                  },
                  icon: const Icon(Icons.fiber_new, size: 20), label: const Text('Show updates')),
            if (_sortable)
              Tooltip(
                message: 'Sort',
                child: TextButton.icon(focusNode: _sortButton, onPressed: _pickSort, icon: const Icon(Icons.sort, size: 20), label: Text(_sort.label)),
              ),
          ]),
        ),
        Expanded(
          child: _items.isEmpty
              ? Center(child: Text('No ${widget.kind.noun} found'))
              : Focus(
                  focusNode: _grid,
                  onKeyEvent: _onGridKey,
                  child: GridView.builder(
                  controller: _scroll,
                  // Build the next rows early: a remote can only move to what exists.
                  scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                  padding: const EdgeInsets.all(12),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 150, childAspectRatio: 0.54, crossAxisSpacing: 8, mainAxisSpacing: 8),
                  itemCount: _items.length,
                  itemBuilder: (_, i) => PosterCard(
                    key: ValueKey(_items[i].id),
                    item: _items[i],
                    focusNode: i == 0 ? _first : null,
                    onTap: () => _open(_items[i]),
                  ),
                )),
        ),
      ],
    );
  }
}

class PosterCard extends StatelessWidget {
  const PosterCard({super.key, required this.item, required this.onTap, this.focusNode});
  final VodItem item;
  final VoidCallback onTap;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return InkWell(
      focusNode: focusNode,
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(4), // so the focus colour frames the poster
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Stack(fit: StackFit.expand, children: [
                  Poster(url: item.poster, kind: item.kind),
                  if (item.quality?.badge case final badge? when badge.isNotEmpty)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(4)),
                        child: Text(badge, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    ),
                ]),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              height: Device.isTv ? 36 : 34,
              child: Text(item.title, style: t.textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }
}

/// A poster fetched through the VPN gateway, or a placeholder.
class Poster extends StatelessWidget {
  const Poster({super.key, required this.url, required this.kind});
  final String url;
  final VodKind kind;

  @override
  Widget build(BuildContext context) {
    final gw = AppController.instance.gateway;
    final blank = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(child: Icon(kind == VodKind.movie ? Icons.movie_outlined : Icons.tv, size: 32)),
    );
    if (gw == null || !AppController.instance.vpnUp || !Gateway.isRoutable(url)) return SizedBox.expand(child: blank);
    final String src;
    try {
      src = gw.fetch(posterUrl(url));
    } catch (_) {
      return SizedBox.expand(child: blank); // a malformed link
    }
    return LayoutBuilder(
      builder: (context, box) => Image.network(
        src,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
        cacheWidth: (box.maxWidth * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 600), // decode at display size
        filterQuality: FilterQuality.low,
        gaplessPlayback: true,
        frameBuilder: (_, child, frame, sync) => frame == null && !sync ? blank : child,
        errorBuilder: (_, __, ___) => blank,
      ),
    );
  }
}
