import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import '../core/epg.dart';
import '../core/gateway.dart';
import '../core/m3u.dart';
import 'favorite_button.dart';
import 'guide_screen.dart';
import 'player_screen.dart';
import 'profile_picker_screen.dart';
import 'route_rebuild.dart';
import 'settings_screen.dart';
import 'setup_screen.dart';
import 'locals_screen.dart';
import 'on_demand_section.dart';
import 'sports_screen.dart';
import 'sync_client_screen.dart';
import 'sync_ui.dart';
import 'update_banner.dart';
import 'vpn_badge.dart';

const _allGroups = '';
const _favGroup = '\u0000favorites'; // can't clash with a real group name

/// PC admin: every restricted profile's channels combined, or one profile's
/// ('\u0000profile:<id>'). Helps find the channels other viewers watch, e.g.
/// to fix their guide.
const _profilesGroup = '\u0000profiles';
const _profilePrefix = '\u0000profile:';

/// Special entries of the group list (they all start with \u0000).
bool _isSpecial(String g) => g.startsWith('\u0000');

/// A special group entry: id, label, icon.
typedef _Special = (String, String, IconData);

List<_Special> _specialGroups(AppController app) {
  final restricted = [for (final p in app.settings.profiles) if (p.restricted) p];
  if (!app.canManage || restricted.isEmpty) return const [];
  return [
    if (restricted.length > 1)
      (_profilesGroup, 'All profile channels (${app.restrictedProfileChannels().length})', Icons.groups),
    for (final p in restricted)
      ('$_profilePrefix${p.id}', 'Profile: ${p.name} (${app.restrictedProfileChannels(profileId: p.id).length})', Icons.person),
  ];
}

class ChannelsScreen extends StatefulWidget {
  const ChannelsScreen({super.key});

  @override
  State<ChannelsScreen> createState() => _ChannelsScreenState();
}

class _ChannelsScreenState extends State<ChannelsScreen> with RebuildWhenVisible {
  final app = AppController.instance;
  final _search = TextEditingController();
  Timer? _debounce;
  String _query = '';
  String _group = _allGroups;
  late List<Channel> _visible = app.visiblePlaylist?.channels ?? const [];
  Playlist? _filteredFrom;
  Timer? _minute; // keeps "now playing" current

  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
    if (Device.isTv) {
      // Coming back from the TV home screen: put focus back on the list so
      // the remote works straight away.
      _lifecycle = AppLifecycleListener(onResume: () {
        final pf = FocusManager.instance.primaryFocus;
        if (mounted && (ModalRoute.of(context)?.isCurrent ?? false) && (pf == null || pf is FocusScopeNode)) {
          _focusResults();
        }
      });
    }
    _minute = Timer.periodic(const Duration(minutes: 1), (_) {
      if (app.epg != null) rebuild();
    });
  }

  @override
  void dispose() {
    _minute?.cancel();
    app.removeListener(_onApp);
    _debounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _firstChannel.dispose();
    _lifecycle?.dispose();
    super.dispose();
  }

  void _onApp() {
    if (app.settings.activeProfileMissing && mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      // This device's profile was deleted on the PC: ask again.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _switchProfile();
      });
      return;
    }
    final pl = app.visiblePlaylist;
    if (pl != _filteredFrom && _group != _allGroups && !_isSpecial(_group) && !(pl?.groups.contains(_group) ?? false)) {
      _group = _allGroups; // e.g. the profile lost access to this group
    }
    if (_isSpecial(_group) && _group != _favGroup && !_specialGroups(app).any((s) => s.$1 == _group)) {
      _group = _allGroups; // switched to a restricted profile, or the profile was deleted
    }
    _refilter(); // cheap when nothing it depends on changed
    rebuild();
  }

  /// Recomputes the list and starts the guide search, each only if what it
  /// depends on changed.
  void _refilter() {
    final pl = app.visiblePlaylist;
    _filteredFrom = pl;
    if (pl == null) {
      _visible = const [];
      _filterScope = null;
      _startGuideSearch(const [], '');
      return;
    }
    final q = _query.toLowerCase();
    final scope = _scopeOf(pl, _group);
    if (!identical(scope, _filterScope) || q != _filterQuery) {
      _filterScope = scope;
      _filterQuery = q;
      _visible = q.isEmpty ? scope : [for (final c in scope) if (c.searchKey.contains(q)) c];
    }
    _startGuideSearch(scope, q);
  }

  List<Channel>? _filterScope;
  String _filterQuery = '';
  (Playlist, String)? _groupScopeFor;
  List<Channel> _groupScope = const [];

  /// The channels of the selected group, before the search (same list
  /// object until something changes).
  List<Channel> _scopeOf(Playlist pl, String g) {
    if (_isSpecial(g)) {
      return g == _favGroup
          ? app.favoriteChannels
          : app.restrictedProfileChannels(profileId: g == _profilesGroup ? null : g.substring(_profilePrefix.length));
    }
    if (g == _allGroups) return pl.channels;
    if (_groupScopeFor != (pl, g)) {
      _groupScopeFor = (pl, g);
      _groupScope = [for (final c in pl.channels) if (c.group == g) c];
    }
    return _groupScope;
  }

  /// Programmes in the guide matching the search (shown after the channels).
  List<GuideHit> _guideHits = const [];
  (String, List<Channel>, Epg)? _searchedFor;
  int _searchGen = 0;

  /// Guide search runs in short slices between frames (see searchGuideAsync);
  /// a newer search cancels an older one.
  void _startGuideSearch(List<Channel> scope, String q) {
    final epg = app.epg;
    if (epg == null || q.length < 2) {
      _searchGen++;
      _searchedFor = null;
      _guideHits = const [];
      return;
    }
    final key = (q, scope, epg);
    if (_searchedFor == key) return; // already done, or running
    _searchedFor = key;
    final gen = ++_searchGen;
    searchGuideAsync(epg, scope, q, DateTime.now().millisecondsSinceEpoch ~/ 1000, cancelled: () => gen != _searchGen || !mounted)
        .then((hits) {
      if (hits == null || gen != _searchGen || !mounted) return;
      rebuild(() => _guideHits = hits);
    });
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), () {
      setState(() {
        _query = v.trim();
        _refilter();
      });
    });
  }

  void _setGroup(String g) => setState(() {
        _group = g;
        _refilter();
      });

  void _open(int i) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(channels: _visible, startIndex: i)));
  }

  /// Plays the channel of a guide result; channel up/down moves through the
  /// other results' channels.
  void _openHit(int j) {
    final chans = <Channel>[];
    var start = 0;
    for (var k = 0; k < _guideHits.length; k++) {
      final c = _guideHits[k].channel;
      final at = chans.indexOf(c);
      if (k == j) start = at >= 0 ? at : chans.length;
      if (at < 0) chans.add(c);
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayerScreen(channels: chans, startIndex: start)));
  }

  Future<void> _logout() async {
    await app.disconnect();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => app.managedByPc ? const SyncClientScreen(autoConnect: false) : const SetupScreen()));
  }

  final _searchFocus = FocusNode(debugLabel: 'search');
  final _firstChannel = FocusNode(debugLabel: 'first channel');

  /// Move focus from the search box to the results (remote/keyboard).
  void _focusResults() {
    if (_firstChannel.context != null) {
      _firstChannel.requestFocus();
    } else {
      _searchFocus.focusInDirection(TraversalDirection.down);
    }
  }

  /// Back/Escape: leave the search box, then clear the search, then hide the
  /// app (Android) rather than closing it.
  void _onBack() {
    if (_searchFocus.hasFocus) {
      _focusResults();
    } else if (_search.text.isNotEmpty) {
      _search.clear();
      _onSearch('');
    } else if (Platform.isAndroid) {
      Device.moveToBack();
    }
  }

  // A text field normally keeps the arrow keys (to move the cursor), which
  // traps TV remotes in it. Here Down goes to the results and Up leaves the
  // field; on TV, Left/Right leave it too. `ignoreTextFields: false` matters:
  // by default a text field ignores directional focus requests.
  Widget _searchField() => Shortcuts(
        shortcuts: {
          const SingleActivator(LogicalKeyboardKey.arrowDown): const DismissIntent(),
          const SingleActivator(LogicalKeyboardKey.arrowUp):
              const DirectionalFocusIntent(TraversalDirection.up, ignoreTextFields: false),
          if (Device.isTv) ...{
            const SingleActivator(LogicalKeyboardKey.arrowLeft):
                const DirectionalFocusIntent(TraversalDirection.left, ignoreTextFields: false),
            const SingleActivator(LogicalKeyboardKey.arrowRight):
                const DirectionalFocusIntent(TraversalDirection.right, ignoreTextFields: false),
          },
          const SingleActivator(LogicalKeyboardKey.escape): const DismissIntent(),
        },
        child: Actions(
          actions: {DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) => _focusResults())},
          child: TextField(
            controller: _search,
            focusNode: _searchFocus,
            onChanged: _onSearch,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _focusResults(),
            decoration: InputDecoration(
              hintText: app.epg != null
                  ? 'Search ${app.visiblePlaylist?.channels.length ?? 0} channels and the guide'
                  : 'Search ${app.visiblePlaylist?.channels.length ?? 0} channels',
              prefixIcon: const Icon(Icons.search),
              border: InputBorder.none,
            ),
          ),
        ),
      );

  Widget _favToggle() => IconButton(
        tooltip: _group == _favGroup ? 'Show all channels' : 'Show favorites',
        isSelected: _group == _favGroup,
        icon: const Icon(Icons.star_border),
        selectedIcon: const Icon(Icons.star, color: Colors.amber),
        onPressed: () => _setGroup(_group == _favGroup ? _allGroups : _favGroup),
      );

  Widget _groupsButton(List<String> groups) =>
      IconButton(tooltip: 'Groups', icon: const Icon(Icons.filter_list), onPressed: () => _pickGroupSheet(groups));

  Widget _guideButton() => IconButton(
        tooltip: 'TV guide',
        icon: const Icon(Icons.calendar_view_day),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => GuideScreen(channels: _visible))),
      );

  Widget _sportsButton() => IconButton(
        tooltip: 'Sports today',
        icon: const Icon(Icons.sports_football),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SportsScreen())),
      );

  Widget _localsButton() => IconButton(
        tooltip: 'Local stations',
        icon: const Icon(Icons.location_city),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const LocalsScreen())),
      );

  /// Phone: sync status; PC: settings.
  void _openSettingsOrSync() {
    if (!app.managedByPc) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
      return;
    }
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Managed by your PC'),
        content: const Column(mainAxisSize: MainAxisSize.min, children: [
          Text('VPN, playlist, guides and profiles are set in the app on your PC; changes there appear here automatically. '
              'Stars you add here are saved on the PC too.'),
          SizedBox(height: 16),
          PhoneSyncStatus(),
        ]),
        actions: [
          if (_showOnDemand)
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                showOnDemandDialog(context);
              },
              child: const Text('Movies and shows'),
            ),
          TextButton(
            onPressed: app.busy
                ? null
                : () {
                    Navigator.pop(ctx);
                    app.resetConnections();
                  },
            child: const Text('Reset connection'),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
        ],
      ),
    );
  }

  /// Phone/TV: on the PC this is in Settings.
  bool get _showOnDemand => app.managedByPc && !app.settings.activeProfile.restricted;

  /// Restricted profiles on the PC don't get the settings.
  bool get _showSettings => app.managedByPc || app.canManage;

  void _switchProfile() =>
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const ProfilePickerScreen()));

  Widget _profileButton() => IconButton(
        tooltip: 'Switch profile (${app.settings.activeProfile.name})',
        icon: ProfileAvatar(profile: app.settings.activeProfile, radius: 13),
        onPressed: _switchProfile,
      );

  PreferredSizeWidget _wideAppBar(List<String> groups, bool wide) => AppBar(
        title: _searchField(),
        actions: [
          _favToggle(),
          if (!wide && groups.isNotEmpty) _groupsButton(groups),
          _guideButton(),
          _sportsButton(),
          _localsButton(),
          if (app.settings.needsProfilePick) _profileButton(),
          if (_showSettings)
            IconButton(
              tooltip: app.managedByPc ? 'Sync with PC' : 'Settings',
              icon: Icon(app.managedByPc ? Icons.sync : Icons.settings),
              onPressed: _openSettingsOrSync,
            ),
          IconButton(
              tooltip: 'Reload playlist', icon: const Icon(Icons.refresh), onPressed: app.vpnUp && !app.busy ? app.reloadPlaylist : null),
          const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: VpnBadge()),
          IconButton(tooltip: 'Disconnect', icon: const Icon(Icons.logout), onPressed: _logout),
        ],
      );

  /// Phones: search on its own row; rarely used actions in a ⋮ menu.
  PreferredSizeWidget _compactAppBar(List<String> groups) => AppBar(
        titleSpacing: 8,
        title: const VpnBadge(compact: true),
        actions: [
          _favToggle(),
          if (groups.isNotEmpty) _groupsButton(groups),
          _guideButton(),
          _sportsButton(),
          _localsButton(),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'settings':
                  _openSettingsOrSync();
                case 'ondemand':
                  showOnDemandDialog(context);
                case 'profile':
                  _switchProfile();
                case 'reload':
                  app.reloadPlaylist();
                case 'disconnect':
                  _logout();
              }
            },
            itemBuilder: (_) => [
              if (app.settings.needsProfilePick)
                PopupMenuItem(
                  value: 'profile',
                  child: ListTile(
                    leading: ProfileAvatar(profile: app.settings.activeProfile, radius: 12),
                    title: Text('Switch profile (${app.settings.activeProfile.name})'),
                  ),
                ),
              if (_showSettings)
                PopupMenuItem(
                value: 'settings',
                child: ListTile(
                  leading: Icon(app.managedByPc ? Icons.sync : Icons.settings),
                  title: Text(app.managedByPc ? 'Sync with PC' : 'Settings'),
                ),
              ),
              if (_showOnDemand)
                const PopupMenuItem(
                  value: 'ondemand',
                  child: ListTile(leading: Icon(Icons.movie_outlined), title: Text('Movies and shows')),
                ),
              PopupMenuItem(
                value: 'reload',
                enabled: app.vpnUp && !app.busy,
                child: const ListTile(leading: Icon(Icons.refresh), title: Text('Reload channels')),
              ),
              const PopupMenuItem(value: 'disconnect', child: ListTile(leading: Icon(Icons.logout), title: Text('Disconnect'))),
            ],
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(52),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(24),
              child: SizedBox(height: 44, child: _searchField()),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 900;
    final compact = width < 700;
    final groups = app.visiblePlaylist?.groups ?? const <String>[];
    return PopScope(
      // Android: Back never closes the app from here (see _onBack).
      canPop: !Platform.isAndroid,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
        appBar: compact ? _compactAppBar(groups) : _wideAppBar(groups, wide),
        body: Column(
          children: [
            if (!app.vpnUp)
              MaterialBanner(
                backgroundColor: Theme.of(context).colorScheme.errorContainer,
                content: Text('VPN is ${app.vpn.state}. Playback and all network access are blocked.'
                    '${app.vpn.error != null ? '\n${app.vpn.error}' : ''}'),
                actions: [TextButton(onPressed: _logout, child: const Text('Back to setup'))],
              ),
            const SaveErrorBanner(),
            const UpdateBanner(),
            if (app.busy) const LinearProgressIndicator(),
            Expanded(
              child: Row(
                children: [
                  if (wide)
                    SizedBox(
                      width: 260,
                      child: _GroupList(
                        groups: groups,
                        specials: _specialGroups(app),
                        selected: _group,
                        onSelect: _setGroup,
                        favCount: app.favoriteChannels.length,
                      ),
                    ),
                  if (wide) const VerticalDivider(width: 1),
                  Expanded(child: _channelList()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _channelList() {
    if (_visible.isEmpty && _guideHits.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _group == _favGroup && _query.isEmpty
                ? 'No favorites yet.\nTap the ☆ next to a channel, or the ☆ in the player, to add one.'
                : 'No channels',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final gw = app.gateway;
    final logos = app.settings.showLogos && gw != null && app.vpnUp;
    final epg = app.epg;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final hits = _guideHits;
    final now = DateTime.now();
    return ListView.builder(
      itemCount: _visible.length + (hits.isEmpty ? 0 : hits.length + 1),
      itemExtent: 60, // fixed extent: O(1) layout for huge lists
      itemBuilder: (context, i) {
        if (i >= _visible.length) {
          if (i == _visible.length) return _guideHeader(hits.length);
          final j = i - _visible.length - 1;
          final h = hits[j];
          final c = h.channel;
          final routable = Gateway.isRoutable(c.url);
          return ListTile(
            key: ValueKey('hit:${c.index}:${h.programme.start}'),
            focusNode: _visible.isEmpty && j == 0 ? _firstChannel : null,
            enabled: routable,
            leading: SizedBox.square(
              dimension: 40,
              child: logos && c.logo.isNotEmpty && Gateway.isRoutable(c.logo) ? _Logo(gw.fetch(c.logo)) : const Icon(Icons.event),
            ),
            title: Text(h.programme.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${c.name}  ·  ${whenLabel(h.programme, now)}', maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: h.programme.start * 1000 <= now.millisecondsSinceEpoch
                ? Icon(Icons.play_circle_outline, color: Theme.of(context).colorScheme.primary)
                : null,
            onTap: routable && app.vpnUp ? () => _openHit(j) : null,
          );
        }
        final c = _visible[i];
        final routable = Gateway.isRoutable(c.url);
        final (cur, next) = epg?.nowNext(c, nowSec) ?? (null, null);
        final subtitle = !routable
            ? 'Unsupported protocol (cannot route through VPN)'
            : cur != null
                ? '${cur.title}  ${timeRange(cur)}${next != null ? '  ·  Next: ${next.title}' : ''}'
                : next != null
                    ? 'Next: ${next.title}  ${hhmm(next.startTime)}'
                    : c.group;
        return ListTile(
          key: ValueKey(c.index),
          // TV: start on the first channel, not the search box.
          focusNode: i == 0 ? _firstChannel : null,
          autofocus: i == 0 && Device.isTv,
          enabled: routable,
          leading: SizedBox.square(
            dimension: 40,
            child: logos && c.logo.isNotEmpty && Gateway.isRoutable(c.logo) ? _Logo(gw.fetch(c.logo)) : const Icon(Icons.live_tv),
          ),
          title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: FavoriteButton(channel: c),
          onTap: routable && app.vpnUp ? () => _open(i) : null,
          onLongPress: () => app.toggleFavorite(c),
        );
      },
    );
  }

  Widget _guideHeader(int n) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Row(children: [
        Icon(Icons.calendar_view_day, size: 18, color: t.colorScheme.primary),
        const SizedBox(width: 8),
        Text(n >= 200 ? 'In the guide (first 200)' : 'In the guide ($n)',
            style: t.textTheme.titleSmall?.copyWith(color: t.colorScheme.primary)),
      ]),
    );
  }

  void _pickGroupSheet(List<String> groups) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => _GroupList(
        groups: groups,
        specials: _specialGroups(app),
        selected: _group,
        favCount: app.favoriteChannels.length,
        onSelect: (g) {
          Navigator.pop(ctx);
          _setGroup(g);
        },
      ),
    );
  }
}

class _GroupList extends StatelessWidget {
  const _GroupList({
    required this.groups,
    required this.selected,
    required this.onSelect,
    required this.favCount,
    this.specials = const [],
  });
  final List<String> groups;
  final List<_Special> specials;
  final String selected;
  final ValueChanged<String> onSelect;
  final int favCount;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      itemCount: groups.length + 2 + specials.length,
      itemExtent: 44,
      itemBuilder: (context, i) {
        final sp = i >= 2 && i < 2 + specials.length ? specials[i - 2] : null;
        final g = switch (i) { 0 => _allGroups, 1 => _favGroup, _ => sp?.$1 ?? groups[i - 2 - specials.length] };
        return ListTile(
          dense: true,
          selected: g == selected,
          leading: i == 1
              ? const Icon(Icons.star, color: Colors.amber, size: 20)
              : sp != null
                  ? Icon(sp.$3, size: 20)
                  : null,
          title: Text(
            switch (i) { 0 => 'All channels', 1 => 'Favorites ($favCount)', _ => sp?.$2 ?? g },
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => onSelect(g),
        );
      },
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo(this.url);
  final String url;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Image.network(
      url,
      cacheWidth: (40 * dpr).round(), // decode at display size
      fit: BoxFit.contain,
      filterQuality: FilterQuality.low,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => const Icon(Icons.live_tv),
    );
  }
}
