import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/tmdb.dart';

/// PC Settings: the TMDB key that movie genres are looked up with.
class MovieGenresSection extends StatefulWidget {
  const MovieGenresSection({super.key});

  @override
  State<MovieGenresSection> createState() => _MovieGenresSectionState();
}

class _MovieGenresSectionState extends State<MovieGenresSection> {
  final app = AppController.instance;
  final tmdb = TmdbGenres.instance;
  late final _key = TextEditingController(text: app.settings.tmdbKey);
  bool _show = false;
  String? _problem;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final k = _key.text.trim();
    final ok = k.isEmpty || TmdbGenres.validKey(k);
    setState(() => _problem = ok ? null : 'This should be the "API Key": 32 letters and digits (not the longer "Read Access Token").');
    if (ok) await app.setTmdbKey(k);
  }

  String get _status {
    final known = tmdb.known.values.where((m) => m.released != null).length, waiting = tmdb.waiting;
    if (app.settings.tmdbKey.isEmpty) return 'No key yet: genres, dates and ratings are only what your provider sends.';
    if (waiting > 0) {
      final minutes = (waiting / 600).ceil();
      return '$known titles looked up, $waiting to go${tmdb.running ? ' (about $minutes min)' : app.vpnUp ? '' : ' (waiting for the VPN)'}.';
    }
    return known == 0 ? 'Open Movies or TV Shows once to start.' : '$known titles looked up. New ones are added every night at 1:30 AM while this app runs, and when you open Movies or TV Shows.';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app, tmdb]),
        builder: (context, _) {
          final theme = Theme.of(context);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Genres, dates and ratings', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              const Text("Your provider doesn't say what genre a movie is, and often not when it came out. With a free key from "
                  'themoviedb.org, this PC looks that up through the VPN and shares the result with your phone and TV.'),
              const SizedBox(height: 12),
              TextField(
                controller: _key,
                obscureText: !_show,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  labelText: 'TMDB API key',
                  errorText: _problem,
                  errorMaxLines: 2,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _show ? 'Hide key' : 'Show key',
                    icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _show = !_show),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save), label: const Text('Save key')),
              const SizedBox(height: 8),
              Text(_status),
              if (tmdb.error != null) Text(tmdb.error!, style: TextStyle(color: theme.colorScheme.error)),
              const SizedBox(height: 8),
              const TmdbNotice(),
            ],
          );
        },
      );
}

/// TMDB asks every app that uses its data to show this.
class TmdbNotice extends StatelessWidget {
  const TmdbNotice({super.key});

  @override
  Widget build(BuildContext context) => Text(
        'Genres, dates and ratings from TMDB. This product uses the TMDB API but is not endorsed or certified by TMDB.',
        style: Theme.of(context).textTheme.bodySmall,
      );
}
