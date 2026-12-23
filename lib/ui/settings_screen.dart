import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/epg.dart';
import 'epg_url_list.dart';
import 'favorites_guide_screen.dart';
import 'movie_genres_section.dart';
import 'on_demand_section.dart';
import 'playlist_source_fields.dart';
import 'profiles_screen.dart';
import 'sync_ui.dart';
import 'update_banner.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final app = AppController.instance;
  final _epgList = GlobalKey<EpgUrlListState>();
  late bool _usePlaylistEpg = app.settings.usePlaylistEpg;
  late bool _logos = app.settings.showLogos;
  final _form = GlobalKey<FormState>();

  final _source = GlobalKey<PlaylistSourceFieldsState>();
  final _playlistForm = GlobalKey<FormState>();
  String? _playlistMsg;
  bool _playlistOk = false;

  Future<void> _switchPlaylist() async {
    if (!(_playlistForm.currentState?.validate() ?? false)) return;
    final v = _source.currentState?.value;
    if (v == null) return;
    setState(() => _playlistMsg = null);
    final err = await app.changePlaylist(v);
    if (!mounted) return;
    setState(() {
      _playlistOk = err == null;
      _playlistMsg = err ?? 'Loaded ${app.playlist?.channels.length ?? 0} channels.';
    });
  }

  Widget _playlistSection(ThemeData theme) {
    return Form(
      key: _playlistForm,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Playlist', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          const Text('Switch playlist or provider login. A new login resets the VPN connection and all streams, '
              'here and on your phone and TV, so nothing keeps using the old one.'),
          const SizedBox(height: 12),
          PlaylistSourceFields(key: _source, initial: app.settings.sourceValue, onSubmit: _switchPlaylist),
          const SizedBox(height: 8),
          Row(
            children: [
              FilledButton.icon(
                onPressed: app.busy || !app.vpnUp ? null : _switchPlaylist,
                icon: const Icon(Icons.playlist_play),
                label: const Text('Load playlist'),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: app.busy ? null : app.resetConnections,
                icon: const Icon(Icons.restart_alt),
                label: const Text('Reset connection'),
              ),
              const SizedBox(width: 12),
              if (app.busy) const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            ],
          ),
          if (_playlistMsg != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_playlistMsg!, style: TextStyle(color: _playlistOk ? Colors.green : theme.colorScheme.error)),
            ),
          const Divider(height: 40),
        ],
      ),
    );
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    final urls = _epgList.currentState?.value ?? app.settings.epgUrl;
    await app.updateGuideSettings(epgUrl: urls, usePlaylistEpg: _usePlaylistEpg, showLogos: _logos);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final headerUrls = {...?app.playlist?.epgUrls, ...app.settings.providerEpgUrls}.toList();
          final epg = app.epg;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const SaveErrorBanner(),
              Text('Profiles', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              Text('${app.settings.profiles.length} profile${app.settings.profiles.length == 1 ? '' : 's'}: '
                  '${app.settings.profiles.map((p) => p.restricted ? '${p.name} (restricted)' : p.name).join(', ')}'),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProfilesScreen())),
                  icon: const Icon(Icons.people),
                  label: const Text('Manage profiles'),
                ),
              ),
              const Divider(height: 40),
              const PcSyncSection(),
              const UpdateSection(),
              _playlistSection(theme),
              Text('Movies and TV shows', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              const OnDemandSection(),
              const SizedBox(height: 24),
              const MovieGenresSection(),
              const Divider(height: 40),
              Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('TV guide (EPG)', style: theme.textTheme.titleLarge),
                    const SizedBox(height: 4),
                    const Text('XMLTV guides (.xml or .xml.gz). They are downloaded through the VPN tunnel, '
                        'like everything else. Channels are matched by tvg-id first, then by name.'),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text("Use the playlist / provider's own guide"),
                      subtitle: Text(headerUrls.isEmpty ? 'This playlist does not declare a guide' : headerUrls.map(redactUrl).join('\n'),
                          maxLines: 4, overflow: TextOverflow.ellipsis),
                      value: _usePlaylistEpg,
                      onChanged: (v) => setState(() => _usePlaylistEpg = v),
                    ),
                    const SizedBox(height: 8),
                    EpgUrlList(
                      key: _epgList,
                      initial: app.settings.epgUrl,
                      helperText: 'Merged with the playlist guide.',
                    ),
                    const SizedBox(height: 16),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Show channel logos'),
                      subtitle: const Text('Logos are fetched through the VPN too'),
                      value: _logos,
                      onChanged: (v) => setState(() => _logos = v),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        FilledButton.icon(
                          onPressed: app.epgLoading ? null : _save,
                          icon: const Icon(Icons.save),
                          label: const Text('Save & reload guide'),
                        ),
                        const SizedBox(width: 12),
                        if (app.epgLoading) const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const FavoritesGuideScreen())),
                      icon: const Icon(Icons.manage_search),
                      label: const Text('Find guide for favorites'),
                    ),
                    const SizedBox(height: 24),
                    Text('Guide status', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (app.epgLoading) const Text('Downloading and parsing guide through the VPN…'),
                    if (!app.epgLoading && epg == null && app.epgError == null) const Text('No guide loaded.'),
                    if (epg != null)
                      Text('${epg.programmes} programmes for ${epg.matchedChannels} of ${app.playlist?.channels.length ?? 0} '
                          'channels · loaded ${hhmm(epg.loadedAt)}'),
                    for (final s in epg?.sources ?? const <EpgSource>[])
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(s.ok ? Icons.check_circle : Icons.error, color: s.ok ? Colors.green : theme.colorScheme.error),
                        title: Text(redactUrl(s.url), maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(s.ok ? '${s.channels} channels matched · ${s.programmes} programmes' : (s.error ?? 'failed')),
                      ),
                    if (app.epgError != null && !app.epgLoading)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(app.epgError!, style: TextStyle(color: theme.colorScheme.error)),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
