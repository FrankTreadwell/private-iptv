import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/epg.dart';
import '../core/settings_store.dart';
import '../core/vpn_core.dart';
import 'channels_screen.dart';
import 'epg_url_list.dart';
import 'playlist_source_fields.dart';

class SetupScreen extends StatefulWidget {
  /// [autoConnect] is true only for the screen shown at app launch; after a
  /// manual disconnect the user stays here until they press Connect.
  const SetupScreen({super.key, this.autoConnect = false});
  final bool autoConnect;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final app = AppController.instance;
  late final _user = TextEditingController(text: app.settings.username);
  late final _pass = TextEditingController(text: app.settings.password);
  final _source = GlobalKey<PlaylistSourceFieldsState>();
  final _epgList = GlobalKey<EpgUrlListState>();
  late bool _usePlaylistEpg = app.settings.usePlaylistEpg;
  late String _region = app.settings.region;
  late bool _remember = app.settings.remember;
  late bool _auto = app.settings.autoConnect;
  late bool _logos = app.settings.showLogos;
  bool _hidePass = true;
  List<PiaRegion>? _regions;
  String? _regionsError;
  final _form = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    _loadRegions();
    if (widget.autoConnect && app.settings.autoConnect && app.settings.complete) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _connect());
    }
  }

  Future<void> _loadRegions() async {
    try {
      final rs = await VpnCore.regions();
      if (mounted) setState(() => _regions = rs);
    } catch (e) {
      if (mounted) setState(() => _regionsError = '$e');
    }
  }

  Future<void> _connect() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    final s = Settings(
      username: _user.text.trim(),
      password: _pass.text,
      region: _region,
      remember: _remember,
      autoConnect: _auto,
      showLogos: _logos,
      epgUrl: _epgList.currentState?.value ?? app.settings.epgUrl,
      usePlaylistEpg: _usePlaylistEpg,
      favorites: app.settings.favorites,
      guideMaps: app.settings.guideMaps,
    )..apply(_source.currentState?.value ?? app.settings.sourceValue);
    final ok = await app.connectAndLoad(s);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const ChannelsScreen()));
    }
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListenableBuilder(
              listenable: app,
              builder: (context, _) => Form(
                key: _form,
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  shrinkWrap: true,
                  children: [
                    Text('Private IPTV', style: Theme.of(context).textTheme.headlineMedium),
                    const SizedBox(height: 4),
                    const Text('All traffic goes through a Private Internet Access WireGuard tunnel. '
                        'If the tunnel cannot be established, nothing plays.'),
                    const SizedBox(height: 24),
                    TextFormField(
                      controller: _user,
                      autofillHints: const [AutofillHints.username],
                      decoration: const InputDecoration(labelText: 'PIA username (p1234567)', border: OutlineInputBorder()),
                      validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _pass,
                      obscureText: _hidePass,
                      autofillHints: const [AutofillHints.password],
                      decoration: InputDecoration(
                        labelText: 'PIA password',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(_hidePass ? Icons.visibility : Icons.visibility_off),
                          onPressed: () => setState(() => _hidePass = !_hidePass),
                        ),
                      ),
                      validator: (v) => (v == null || v.isEmpty) ? 'Required' : null,
                    ),
                    const SizedBox(height: 12),
                    _regionPicker(),
                    const SizedBox(height: 24),
                    Text('IPTV playlist', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    PlaylistSourceFields(key: _source, initial: app.settings.sourceValue),
                    const SizedBox(height: 12),
                    EpgUrlList(
                      key: _epgList,
                      initial: app.settings.epgUrl,
                      helperText: 'Optional XMLTV guides. Editable later in Settings.',
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text("Use the playlist / provider's own guide if it has one"),
                      value: _usePlaylistEpg,
                      onChanged: (v) => setState(() => _usePlaylistEpg = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Remember credentials (OS secure storage)'),
                      value: _remember,
                      onChanged: (v) => setState(() => _remember = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Connect automatically on launch'),
                      value: _auto && _remember,
                      onChanged: _remember ? (v) => setState(() => _auto = v) : null,
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Show channel logos'),
                      subtitle: const Text('Logos are fetched through the VPN too'),
                      value: _logos,
                      onChanged: (v) => setState(() => _logos = v),
                    ),
                    const SizedBox(height: 12),
                    if (app.error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(redactUrl(app.error!), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                      ),
                    FilledButton.icon(
                      onPressed: app.busy ? null : _connect,
                      icon: app.busy
                          ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.vpn_lock),
                      label: Text(app.busy ? (app.busyText ?? 'Working…') : 'Connect VPN & load channels'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _regionPicker() {
    final items = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: 'auto', child: Text('Auto (fastest)')),
      for (final r in _regions ?? const <PiaRegion>[])
        DropdownMenuItem(value: r.id, child: Text(r.geo ? '${r.name} (virtual)' : r.name, overflow: TextOverflow.ellipsis)),
    ];
    final value = items.any((i) => i.value == _region) ? _region : 'auto';
    return DropdownButtonFormField<String>(
      key: ValueKey(_regions?.length ?? 0), // re-init once regions arrive so a saved region shows
      initialValue: value,
      isExpanded: true,
      menuMaxHeight: 420,
      decoration: InputDecoration(
        labelText: 'PIA region',
        border: const OutlineInputBorder(),
        helperText: _regionsError != null ? 'Could not load region list ($_regionsError)' : (_regions == null ? 'Loading regions…' : null),
      ),
      items: items,
      onChanged: (v) => setState(() => _region = v ?? 'auto'),
    );
  }
}
