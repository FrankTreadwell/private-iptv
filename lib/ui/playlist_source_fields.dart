import 'package:flutter/material.dart';

import '../core/settings_store.dart';

/// Lets the user choose between a plain M3U URL and a provider login
/// (server + username + password). Must sit inside a [Form]; read the
/// result with `key.currentState!.value`.
class PlaylistSourceFields extends StatefulWidget {
  const PlaylistSourceFields({super.key, required this.initial, this.onSubmit});
  final PlaylistSourceValue initial;
  final VoidCallback? onSubmit;

  @override
  State<PlaylistSourceFields> createState() => PlaylistSourceFieldsState();
}

class PlaylistSourceFieldsState extends State<PlaylistSourceFields> {
  late PlaylistSource _source = widget.initial.source;
  late final _url = TextEditingController(text: widget.initial.m3uUrl);
  late final _server = TextEditingController(text: widget.initial.server);
  late final _user = TextEditingController(text: widget.initial.user);
  late final _pass = TextEditingController(text: widget.initial.pass);
  bool _hidePass = true;

  PlaylistSourceValue get value => PlaylistSourceValue(
        _source,
        _url.text.trim(),
        _server.text.trim().isEmpty ? '' : Settings.normalizeServer(_server.text),
        _user.text.trim(),
        _pass.text,
      );

  @override
  void dispose() {
    _url.dispose();
    _server.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  static String? _required(String? v) => (v == null || v.trim().isEmpty) ? 'Required' : null;

  @override
  Widget build(BuildContext context) {
    final login = _source == PlaylistSource.login;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<PlaylistSource>(
          segments: const [
            ButtonSegment(value: PlaylistSource.m3u, icon: Icon(Icons.link), label: Text('M3U link')),
            ButtonSegment(value: PlaylistSource.login, icon: Icon(Icons.person), label: Text('Provider login')),
          ],
          selected: {_source},
          onSelectionChanged: (s) => setState(() => _source = s.first),
        ),
        const SizedBox(height: 12),
        if (!login)
          TextFormField(
            key: const ValueKey('m3u'),
            controller: _url,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => widget.onSubmit?.call(),
            decoration: const InputDecoration(
              labelText: 'M3U playlist URL',
              hintText: 'http://provider.example/get.php?username=…&type=m3u_plus',
              helperText: 'Links needing a login also work as http://user:pass@host/…',
              helperMaxLines: 2,
              border: OutlineInputBorder(),
            ),
            validator: (v) {
              final s = v?.trim() ?? '';
              if (s.isEmpty) return 'Required';
              if (!s.startsWith('http://') && !s.startsWith('https://')) return 'Must be an http(s) URL';
              return null;
            },
          ),
        if (login) ...[
          TextFormField(
            key: const ValueKey('server'),
            controller: _server,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Server URL',
              hintText: 'http://provider.example:8080',
              helperText: 'The address your provider gave you (Xtream Codes style login)',
              border: OutlineInputBorder(),
            ),
            validator: (v) {
              final s = v?.trim() ?? '';
              if (s.isEmpty) return 'Required';
              if (s.contains('://') && !s.startsWith('http://') && !s.startsWith('https://')) return 'Must be an http(s) URL';
              final u = Uri.tryParse(Settings.normalizeServer(s));
              if (u == null || u.host.isEmpty) return 'Not a valid server address';
              return null;
            },
          ),
          const SizedBox(height: 12),
          TextFormField(
            key: const ValueKey('iptvUser'),
            controller: _user,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'IPTV username', border: OutlineInputBorder()),
            validator: _required,
          ),
          const SizedBox(height: 12),
          TextFormField(
            key: const ValueKey('iptvPass'),
            controller: _pass,
            obscureText: _hidePass,
            autocorrect: false,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => widget.onSubmit?.call(),
            decoration: InputDecoration(
              labelText: 'IPTV password',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_hidePass ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _hidePass = !_hidePass),
              ),
            ),
            validator: (v) => (v == null || v.isEmpty) ? 'Required' : null,
          ),
        ],
      ],
    );
  }
}
