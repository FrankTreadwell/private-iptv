import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/vod.dart';
import '../core/vod_library.dart';
import 'channels_screen.dart';
import 'vod_screen.dart';

/// The app's main screen: Live TV, Movies and TV Shows, kept apart. Each has
/// its own search and categories, and keeps its place while you're in another.
/// Without on-demand access it's just Live TV.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

const _sections = [
  (Icons.live_tv, 'Live TV'),
  (Icons.movie_outlined, 'Movies'),
  (Icons.video_library_outlined, 'TV Shows'),
];

class _HomeScreenState extends State<HomeScreen> {
  final app = AppController.instance;
  int _section = 0;
  final _opened = {0}; // sections are built when first opened
  late bool _onDemand = VodLibrary.instance.available;

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
  }

  @override
  void dispose() {
    app.removeListener(_onApp);
    super.dispose();
  }

  void _onApp() {
    final now = VodLibrary.instance.available;
    if (now == _onDemand) return;
    final leave = !now && _section != 0;
    setState(() {
      _onDemand = now;
      if (!now) {
        _section = 0;
        _opened
          ..clear()
          ..add(0);
      }
    });
    if (leave) {
      // The profile became restricted: also close its open title.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final route = mounted ? ModalRoute.of(context) : null;
        if (route != null) Navigator.of(context).popUntil((r) => r == route || r.isFirst);
      });
    }
  }

  void _go(int i) => setState(() {
        _section = i;
        _opened.add(i);
      });

  Widget _page(int i) => switch (i) {
        0 => ChannelsScreen(active: _section == 0),
        _ => VodScreen(kind: i == 1 ? VodKind.movie : VodKind.series, active: _section == i, onLeave: () => _go(0)),
      };

  @override
  Widget build(BuildContext context) {
    final strip = MediaQuery.sizeOf(context).width >= 700;
    final pages = Stack(
      children: [
        for (var i = 0; i < _sections.length; i++)
          if (_opened.contains(i))
            Positioned.fill(
              key: ValueKey(i),
              child: Offstage(
                offstage: i != _section,
                child: TickerMode(enabled: i == _section, child: ExcludeFocus(excluding: i != _section, child: _page(i))),
              ),
            ),
      ],
    );
    // Same widget tree either way, so a section keeps its state when the
    // window is resized or the phone is turned.
    return Material(
      child: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                if (_onDemand && strip) _strip(),
                Expanded(key: const ValueKey('pages'), child: pages),
              ],
            ),
          ),
          if (_onDemand && !strip)
            NavigationBar(
              height: 64,
              selectedIndex: _section,
              onDestinationSelected: _go,
              destinations: [for (final (icon, label) in _sections) NavigationDestination(icon: Icon(icon), label: label)],
            ),
        ],
      ),
    );
  }

  Widget _strip() {
    final c = Theme.of(context).colorScheme;
    return ColoredBox(
      color: c.surfaceContainer,
      child: SafeArea(
        right: false,
        child: SizedBox(
          width: 76,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (final (i, (icon, label)) in _sections.indexed)
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () => _go(i),
                    borderRadius: BorderRadius.circular(12),
                    child: Semantics(
                      selected: i == _section,
                      button: true,
                      child: SizedBox(
                        width: 72,
                        height: 68,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(icon, color: i == _section ? c.primary : c.onSurfaceVariant),
                            const SizedBox(height: 4),
                            Text(label, style: TextStyle(fontSize: 12, color: i == _section ? c.primary : c.onSurfaceVariant)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
