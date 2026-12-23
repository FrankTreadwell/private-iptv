import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/epg.dart' show redactUrl;
import '../core/on_demand.dart';
import 'movie_genres_section.dart';

/// "Does my provider also have movies and shows?" Used in the PC's Settings
/// and in a dialog on phones and TVs.
class OnDemandSection extends StatefulWidget {
  const OnDemandSection({super.key, this.check, this.autofocus = false});

  /// Replaced in tests; normally [AppController.checkOnDemand].
  final Future<OnDemandReport> Function()? check;

  /// For the TV remote.
  final bool autofocus;

  @override
  State<OnDemandSection> createState() => _OnDemandSectionState();
}

class _OnDemandSectionState extends State<OnDemandSection> {
  final app = AppController.instance;
  OnDemandReport? _report;
  String? _error;
  bool _checking = false;
  Object? _checkedSource; // the answer is only shown for this playlist

  /// Changes when the playlist or login does (also when the PC changes it).
  Object get _source {
    final v = app.settings.sourceValue;
    return (v.source, v.m3uUrl, v.server, v.user, v.pass);
  }

  Future<void> _check() async {
    if (_checking) return;
    final source = _source;
    setState(() {
      _checking = true;
      _report = null;
      _error = null;
    });
    OnDemandReport? report;
    String? error;
    try {
      report = await (widget.check ?? app.checkOnDemand)();
    } catch (e) {
      error = redactUrl(e is StateError ? e.message : '$e');
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _report = report;
      _error = error;
      _checkedSource = source;
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final current = _checkedSource == _source;
          final r = current ? _report : null;
          final err = current ? _error : null;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Checks whether your provider also has on-demand movies and series. '
                  "It asks through the VPN and only counts them; browse and play them in Movies and TV Shows."),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                autofocus: widget.autofocus,
                // Stays enabled while checking: disabling it would drop the TV remote's focus.
                onPressed: app.busy || !app.vpnUp ? null : _check,
                icon: _checking
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.movie_outlined),
                label: Text(_checking ? 'Checking…' : 'Check for movies and shows'),
              ),
              if (!app.vpnUp) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Available when the VPN is connected.')),
              if (r != null) ...[
                const SizedBox(height: 8),
                Text(r.movies.describe('Movies')),
                Text(r.series.describe(r.fromApi ? 'TV shows' : 'TV episodes')),
                if (!r.fromApi) const Text('Counted from the links in your M3U playlist.'),
              ],
              if (err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(err, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          );
        },
      );
}

/// Phones and TVs, which have no settings screen.
Future<void> showOnDemandDialog(BuildContext context) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Movies and TV shows'),
        scrollable: true,
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [OnDemandSection(autofocus: true), SizedBox(height: 16), TmdbNotice()],
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
