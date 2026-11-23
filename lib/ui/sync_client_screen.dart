import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/device.dart';
import 'channels_screen.dart';
import 'sync_ui.dart';
import 'vpn_badge.dart';

/// Phone start screen. Nothing to configure: settings come from the PC.
/// Connects as soon as it has settings (cached from the last sync, or the
/// first ones the PC sends), then opens the channel list.
class SyncClientScreen extends StatefulWidget {
  const SyncClientScreen({super.key, this.autoConnect = true});

  /// False after a manual disconnect, so it doesn't reconnect by itself.
  final bool autoConnect;

  @override
  State<SyncClientScreen> createState() => _SyncClientScreenState();
}

class _SyncClientScreenState extends State<SyncClientScreen> {
  final app = AppController.instance;
  String? _triedWith; // settings of the last automatic attempt

  @override
  void initState() {
    super.initState();
    app.addListener(_maybeConnect);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeConnect());
  }

  @override
  void dispose() {
    app.removeListener(_maybeConnect);
    super.dispose();
  }

  void _maybeConnect() {
    if (!widget.autoConnect || !mounted || !app.settings.complete || app.busy || app.vpnUp) return;
    // One automatic attempt per set of settings: if it fails, the next
    // change from the PC (e.g. fixed password) retries by itself.
    final fp = app.settings.vpnFingerprint + app.settings.playlistFingerprint;
    if (fp == _triedWith) return;
    _triedWith = fp;
    _connect();
  }

  Future<void> _connect() async {
    final ok = await app.connectAndLoad(app.settings);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const ChannelsScreen()));
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: false, // Back hides the app instead of closing (and reloading) it
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Device.moveToBack();
      },
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: ListenableBuilder(
                listenable: app,
                builder: (context, _) => ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(24),
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text('Private IPTV', style: theme.textTheme.headlineMedium)),
                        const VpnBadge(),
                      ],
                    ),
                    const SizedBox(height: 4),
                    const Text('Settings come from the app on your PC. Everything plays through the PIA VPN; '
                        'if the VPN cannot connect, nothing plays.'),
                    const SizedBox(height: 32),
                    const PhoneSyncStatus(),
                    const SizedBox(height: 32),
                    if (app.error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(app.error!, style: TextStyle(color: theme.colorScheme.error)),
                      ),
                    if (app.settings.complete)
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
}
