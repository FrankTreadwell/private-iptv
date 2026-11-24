import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_controller.dart';
import '../core/m3u.dart';
import '../core/settings_store.dart';
import 'profile_picker_screen.dart';

/// PC, admin only: add, edit and remove profiles. Changes are saved at once
/// and sent to every device.
class ProfilesScreen extends StatelessWidget {
  const ProfilesScreen({super.key});

  Future<void> _edit(BuildContext context, Profile? p) async {
    final app = AppController.instance;
    final result = await Navigator.of(context).push<_EditResult>(
      MaterialPageRoute(builder: (_) => ProfileEditScreen(profile: p?.copy())),
    );
    if (result == null) return;
    final list = [for (final x in app.settings.profiles) x.copy()];
    final i = list.indexWhere((x) => x.id == result.profile.id);
    if (result.delete) {
      if (i >= 0) list.removeAt(i);
    } else if (i >= 0) {
      list[i] = result.profile;
    } else {
      list.add(result.profile);
    }
    await app.saveProfiles(list);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppController.instance;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Profiles')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, null),
        icon: const Icon(Icons.person_add),
        label: const Text('Add profile'),
      ),
      body: ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final profiles = app.settings.profiles;
          final openAdmins = profiles.where((p) => !p.restricted && !p.hasPin).map((p) => p.name).toList();
          final anyRestricted = profiles.any((p) => p.restricted);
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              const Text('Admin profiles see every channel and can change settings on this PC. '
                  'Restricted profiles see only the channels you assign. Every profile keeps its own favorites. '
                  'Profiles appear on your phone and TV too; each device remembers who used it last.'),
              if (anyRestricted && openAdmins.isNotEmpty)
                Card(
                  margin: const EdgeInsets.only(top: 16),
                  color: theme.colorScheme.errorContainer,
                  child: ListTile(
                    leading: const Icon(Icons.lock_open),
                    title: Text('Set a PIN on ${openAdmins.join(', ')}'),
                    subtitle: const Text('Without a PIN, anyone using a restricted profile can switch to an admin profile.'),
                  ),
                ),
              const SizedBox(height: 16),
              for (final p in profiles)
                ListTile(
                  leading: ProfileAvatar(profile: p),
                  title: Text(p.name + (p.id == app.settings.activeProfile.id ? '  (you)' : '')),
                  subtitle: Text([
                    p.restricted ? 'Restricted · ${_accessSummary(p)}' : 'Admin · all channels',
                    '${p.favorites.length} favorites',
                    if (p.hasPin) 'PIN',
                  ].join(' · ')),
                  trailing: const Icon(Icons.edit),
                  onTap: () => _edit(context, p),
                ),
            ],
          );
        },
      ),
    );
  }
}

String _accessSummary(Profile p) {
  final g = p.allowedGroups.length, c = p.allowedChannels.length;
  if (g == 0 && c == 0) return 'no channels assigned';
  return [if (g > 0) '$g group${g == 1 ? '' : 's'}', if (c > 0) '$c channel${c == 1 ? '' : 's'}'].join(' + ');
}

class _EditResult {
  _EditResult(this.profile, {this.delete = false});
  final Profile profile;
  final bool delete;
}

class ProfileEditScreen extends StatefulWidget {
  /// [profile] is a copy to edit; null adds a new profile.
  const ProfileEditScreen({super.key, this.profile});
  final Profile? profile;

  @override
  State<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends State<ProfileEditScreen> {
  final app = AppController.instance;
  late final Profile _p = widget.profile ?? Profile(id: Profile.newId(), name: '', kind: ProfileKind.restricted);
  late final _name = TextEditingController(text: _p.name);
  late final _pin = TextEditingController(text: _p.pin);
  final _form = GlobalKey<FormState>();
  bool get _isNew => widget.profile == null;

  /// Another admin exists, so this one may become restricted or be deleted.
  bool get _otherAdmin => app.settings.profiles.any((x) => x.id != _p.id && !x.restricted);
  bool get _isActive => _p.id == app.settings.activeProfile.id;

  @override
  void dispose() {
    _name.dispose();
    _pin.dispose();
    super.dispose();
  }

  /// Back keeps the changes, like Save (it used to drop them silently, e.g.
  /// freshly assigned channels). A new profile nobody named is just dropped;
  /// changes that don't validate ask first.
  Future<void> _leave() async {
    if (_isNew && _name.text.trim().isEmpty) {
      Navigator.pop(context);
      return;
    }
    if (_form.currentState?.validate() ?? false) {
      _save();
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('Some fields need fixing before this profile can be saved.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Discard')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  void _save() {
    if (!(_form.currentState?.validate() ?? false)) return;
    _p
      ..name = _name.text.trim()
      ..pin = _pin.text;
    if (!_p.restricted) {
      _p.allowedChannels = [];
      _p.allowedGroups = [];
    }
    Navigator.pop(context, _EditResult(_p));
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${_p.name}"?'),
        content: const Text('Its favorites and channel assignments are removed from this PC and all devices.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok == true && mounted) Navigator.pop(context, _EditResult(_p, delete: true));
  }

  Future<void> _editChannels() async {
    final r = await Navigator.of(context).push<(Set<String>, Set<String>)>(
      MaterialPageRoute(builder: (_) => ChannelAccessScreen(groups: _p.allowedGroups.toSet(), channels: _p.allowedChannels.toSet())),
    );
    if (r == null) return;
    setState(() {
      _p.allowedGroups = r.$1.toList();
      _p.allowedChannels = r.$2.toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canDemote = _otherAdmin && !_isActive;
    return PopScope(
      canPop: false, // Back goes through _leave (Navigator.pop still works)
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isNew ? 'New profile' : 'Edit profile'),
          actions: [
            if (!_isNew)
              IconButton(
                tooltip: _isActive
                    ? 'You cannot delete the profile you are using'
                    : (!_p.restricted && !_otherAdmin ? 'The last admin profile cannot be deleted' : 'Delete profile'),
                icon: const Icon(Icons.delete_outline),
                onPressed: _isActive || (!_p.restricted && !_otherAdmin) ? null : _delete,
              ),
          ],
        ),
        body: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextFormField(
                controller: _name,
                autofocus: _isNew,
                decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder()),
                validator: (v) {
                  final n = v?.trim() ?? '';
                  if (n.isEmpty) return 'Required';
                  if (app.settings.profiles.any((x) => x.id != _p.id && x.name.toLowerCase() == n.toLowerCase())) {
                    return 'Another profile has this name';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              Text('Type', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              SegmentedButton<ProfileKind>(
                segments: const [
                  ButtonSegment(value: ProfileKind.admin, icon: Icon(Icons.admin_panel_settings), label: Text('Admin')),
                  ButtonSegment(value: ProfileKind.restricted, icon: Icon(Icons.child_care), label: Text('Restricted')),
                ],
                selected: {_p.kind},
                onSelectionChanged: (s) {
                  if (s.first == ProfileKind.restricted && !_isNew && !_p.restricted && !canDemote) return;
                  setState(() => _p.kind = s.first);
                },
              ),
              const SizedBox(height: 4),
              Text(
                _p.restricted
                    ? 'Sees only the channels assigned below. Cannot change settings.'
                    : !_isNew && !canDemote
                        ? 'All channels and settings. (${_isActive ? 'This is the profile you are using' : 'At least one admin profile is needed'}, '
                            'so it stays admin.)'
                        : 'All channels and settings.',
                style: theme.textTheme.bodySmall,
              ),
              if (_p.restricted) ...[
                const SizedBox(height: 16),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.playlist_add_check),
                  title: const Text('Channels this profile can watch'),
                  subtitle: Text(_accessSummary(_p)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _editChannels,
                ),
              ],
              const SizedBox(height: 16),
              TextFormField(
                controller: _pin,
                obscureText: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 8,
                decoration: InputDecoration(
                  labelText: 'PIN (optional)',
                  helperText: _p.restricted
                      ? 'Asked for when someone switches to this profile.'
                      : 'Recommended: stops restricted profiles from switching to this one.',
                  border: const OutlineInputBorder(),
                ),
                validator: (v) => (v ?? '').isNotEmpty && v!.length < 4 ? 'Use 4 to 8 digits' : null,
              ),
              const SizedBox(height: 24),
              FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save), label: const Text('Save')),
            ],
          ),
        ),
      ),
    );
  }
}

/// Choose the groups and single channels a restricted profile may watch.
/// Returns (groups, channel keys), or null when cancelled.
class ChannelAccessScreen extends StatefulWidget {
  const ChannelAccessScreen({super.key, required this.groups, required this.channels});
  final Set<String> groups, channels;

  @override
  State<ChannelAccessScreen> createState() => _ChannelAccessScreenState();
}

class _ChannelAccessScreenState extends State<ChannelAccessScreen> {
  final app = AppController.instance;
  late final Set<String> _groups = {...widget.groups};
  late final Set<String> _channels = {...widget.channels};
  String _query = '';
  bool _onlySelected = false;

  late final Map<String, int> _groupCounts = () {
    final m = <String, int>{};
    for (final c in app.playlist?.channels ?? const <Channel>[]) {
      if (c.group.isNotEmpty) m[c.group] = (m[c.group] ?? 0) + 1;
    }
    return m;
  }();

  List<Channel> get _filteredChannels {
    final q = _query.toLowerCase();
    final seen = <String>{};
    return [
      for (final c in app.playlist?.channels ?? const <Channel>[])
        if ((q.isEmpty || c.searchKey.contains(q)) &&
            (!_onlySelected || _channels.contains(c.favKey) || _groups.contains(c.group)) &&
            seen.add(c.favKey))
          c,
    ];
  }

  List<String> get _filteredGroups {
    final q = _query.toLowerCase();
    return [
      for (final g in app.playlist?.groups ?? const <String>[])
        if ((q.isEmpty || g.toLowerCase().contains(q)) && (!_onlySelected || _groups.contains(g))) g,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final pl = app.playlist;
    // Back keeps the selection too, same as Done.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, (_groups, _channels));
      },
      child: DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Assign channels'),
            actions: [
              IconButton(
                tooltip: _onlySelected ? 'Show everything' : 'Show only selected',
                isSelected: _onlySelected,
                icon: const Icon(Icons.checklist),
                onPressed: () => setState(() => _onlySelected = !_onlySelected),
              ),
              TextButton(onPressed: () => Navigator.pop(context, (_groups, _channels)), child: const Text('Done')),
            ],
            bottom: TabBar(tabs: [
              Tab(text: 'Groups (${_groups.length})'),
              Tab(text: 'Channels (${_channels.length})'),
            ]),
          ),
          body: pl == null
              ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Connect and load the playlist first.')))
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                      child: TextField(
                        decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search', border: OutlineInputBorder()),
                        onChanged: (v) => setState(() => _query = v.trim()),
                      ),
                    ),
                    Expanded(child: TabBarView(children: [_groupList(), _channelList()])),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _groupList() {
    final groups = _filteredGroups;
    if (groups.isEmpty) return const Center(child: Text('No groups'));
    return ListView.builder(
      itemCount: groups.length,
      itemExtent: 52,
      itemBuilder: (context, i) {
        final g = groups[i];
        return CheckboxListTile(
          value: _groups.contains(g),
          title: Text(g, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${_groupCounts[g] ?? 0} channels'),
          onChanged: (v) => setState(() => v == true ? _groups.add(g) : _groups.remove(g)),
        );
      },
    );
  }

  Widget _channelList() {
    final channels = _filteredChannels;
    if (channels.isEmpty) return const Center(child: Text('No channels'));
    return ListView.builder(
      itemCount: channels.length,
      itemExtent: 56,
      itemBuilder: (context, i) {
        final c = channels[i];
        final viaGroup = _groups.contains(c.group);
        return CheckboxListTile(
          value: viaGroup || _channels.contains(c.favKey),
          title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(viaGroup ? 'Included with group ${c.group}' : c.group, maxLines: 1, overflow: TextOverflow.ellipsis),
          onChanged: viaGroup ? null : (v) => setState(() => v == true ? _channels.add(c.favKey) : _channels.remove(c.favKey)),
        );
      },
    );
  }
}
