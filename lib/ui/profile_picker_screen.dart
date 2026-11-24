import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import '../core/settings_store.dart';
import 'channels_screen.dart';
import 'vpn_badge.dart';

/// After connecting: asks who is watching when there is a choice (or a PIN),
/// otherwise goes straight to the channel list.
void openHome(BuildContext context) {
  final pick = AppController.instance.settings.needsProfilePick;
  Navigator.of(context)
      .pushReplacement(MaterialPageRoute(builder: (_) => pick ? const ProfilePickerScreen() : const ChannelsScreen()));
}

/// Asks for [p]'s PIN if it has one. True when the profile may be opened.
Future<bool> unlockProfile(BuildContext context, Profile p) async {
  if (!p.hasPin) return true;
  return await showDialog<bool>(
        context: context,
        builder: (_) => Platform.isAndroid ? _GroupPinDialog(profile: p) : _PinDialog(profile: p),
      ) ??
      false;
}

class ProfilePickerScreen extends StatelessWidget {
  const ProfilePickerScreen({super.key});

  Future<void> _pick(BuildContext context, Profile p) async {
    if (!await unlockProfile(context, p) || !context.mounted) return;
    await AppController.instance.switchProfile(p.id);
    if (!context.mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const ChannelsScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final app = AppController.instance;
    final theme = Theme.of(context);
    return PopScope(
      canPop: false, // first screen: Back hides the app on Android
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && Platform.isAndroid) Device.moveToBack();
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          actions: const [Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: VpnBadge())],
        ),
        body: ListenableBuilder(
          listenable: app,
          builder: (context, _) {
            final profiles = app.settings.profiles;
            final current = app.settings.activeProfile.id;
            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text("Who's watching?", style: theme.textTheme.headlineMedium),
                    const SizedBox(height: 32),
                    Wrap(
                      spacing: 20,
                      runSpacing: 20,
                      alignment: WrapAlignment.center,
                      children: [
                        for (final p in profiles)
                          _ProfileCard(profile: p, autofocus: p.id == current, onTap: () => _pick(context, p)),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.profile, required this.autofocus, required this.onTap});
  final Profile profile;
  final bool autofocus;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = profile;
    return SizedBox(
      width: 150,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: autofocus,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
            child: Column(
              children: [
                ProfileAvatar(profile: p, radius: 36),
                const SizedBox(height: 12),
                Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (p.hasPin) const Padding(padding: EdgeInsets.only(right: 4), child: Icon(Icons.lock, size: 14)),
                    Text(p.restricted ? 'Restricted' : 'Admin', style: theme.textTheme.bodySmall),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Initial-letter avatar; restricted profiles get a different colour.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({super.key, required this.profile, this.radius = 20});
  final Profile profile;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = profile.name.trim();
    return CircleAvatar(
      radius: radius,
      backgroundColor: profile.restricted ? scheme.tertiaryContainer : scheme.primaryContainer,
      child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase(), style: TextStyle(fontSize: radius * 0.9)),
    );
  }
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.profile});
  final Profile profile;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _pin = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  void _check() {
    if (_pin.text == widget.profile.pin) {
      Navigator.pop(context, true);
    } else {
      setState(() => _error = 'Wrong PIN');
      _pin.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('PIN for ${widget.profile.name}'),
      content: TextField(
        controller: _pin,
        autofocus: true,
        obscureText: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        maxLength: 8,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _check(),
        decoration: InputDecoration(border: const OutlineInputBorder(), errorText: _error, counterText: ''),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: _check, child: const Text('OK')),
      ],
    );
  }
}

/// Android (phone and TV): Google TV style PIN pad with three keys, one per
/// digit group (1-3, 4-6, 7-9 and 0). Easy with a D-pad: no keyboard, no
/// number scrolling. Checks itself once as many keys as the PIN has digits
/// have been pressed. Remote number keys work too and count as their group.
class _GroupPinDialog extends StatefulWidget {
  const _GroupPinDialog({required this.profile});
  final Profile profile;

  @override
  State<_GroupPinDialog> createState() => _GroupPinDialogState();
}

class _GroupPinDialogState extends State<_GroupPinDialog> {
  final _entered = <int>[];
  String? _error;

  int get _length => widget.profile.pin.length;

  void _press(int group) {
    if (_entered.length >= _length) return;
    setState(() {
      _error = null;
      _entered.add(group);
    });
    if (_entered.length < _length) return;
    if (widget.profile.pinMatchesGroups(_entered)) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _error = 'Wrong PIN';
        _entered.clear();
      });
    }
  }

  void _backspace() {
    if (_entered.isEmpty) return;
    setState(() {
      _error = null;
      _entered.removeLast();
    });
  }

  static final _digitKeys = {
    for (var d = 0; d <= 9; d++) ...{
      LogicalKeyboardKey(LogicalKeyboardKey.digit0.keyId + d): '$d',
      LogicalKeyboardKey(LogicalKeyboardKey.numpad0.keyId + d): '$d',
    },
  };

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final digit = _digitKeys[e.logicalKey];
    if (digit != null) {
      _press(Profile.pinGroupOf(digit));
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.backspace || e.logicalKey == LogicalKeyboardKey.delete) {
      _backspace();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Focus(
      onKeyEvent: _onKey,
      child: AlertDialog(
        title: Text('PIN for ${widget.profile.name}', textAlign: TextAlign.center),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < _length; i++)
                    Container(
                      width: 16,
                      height: 16,
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i < _entered.length ? scheme.primary : null,
                        border: Border.all(color: scheme.outline, width: 2),
                      ),
                    ),
                ],
              ),
              SizedBox(
                height: 28,
                child: Center(
                  child: Text(_error ?? '', style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error)),
                ),
              ),
              Row(
                children: [
                  for (var g = 0; g < Profile.pinGroups.length; g++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: FilledButton.tonal(
                          autofocus: g == 0,
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 20),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          onPressed: () => _press(g),
                          child: FittedBox(
                            child: Text(
                              Profile.pinGroups[g].split('').join(' '),
                              style: theme.textTheme.titleLarge,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton.icon(
            onPressed: _backspace, // stays enabled so D-pad focus never lands on a dead button
            icon: const Icon(Icons.backspace_outlined),
            label: const Text('Delete'),
          ),
        ],
      ),
    );
  }
}
