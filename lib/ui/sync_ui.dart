import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/epg.dart' show hhmm;
import '../core/settings_store.dart';
import '../core/sync_controller.dart';
import '../core/watch_history.dart';

/// Root navigator, so the PC can prompt for phone approval on any screen.
final rootNavigatorKey = GlobalKey<NavigatorState>();

/// PC: pops up "Allow this phone?" whenever a new device asks for settings.
class SyncApprovalWatcher extends StatefulWidget {
  const SyncApprovalWatcher({super.key, required this.child});
  final Widget child;

  @override
  State<SyncApprovalWatcher> createState() => _SyncApprovalWatcherState();
}

class _SyncApprovalWatcherState extends State<SyncApprovalWatcher> {
  final _asked = <String>{};
  bool _showing = false;
  PcSyncServer? get _srv => AppController.instance.pcSync;

  @override
  void initState() {
    super.initState();
    _srv?.addListener(_check);
  }

  @override
  void dispose() {
    _srv?.removeListener(_check);
    super.dispose();
  }

  Future<void> _check() async {
    final srv = _srv;
    if (srv == null || _showing) return;
    final d = srv.pending.where((d) => !_asked.contains(d.pub)).firstOrNull;
    final ctx = rootNavigatorKey.currentContext;
    if (d == null || ctx == null) return;
    _asked.add(d.pub);
    _showing = true;
    final action = await showDialog<String>(
      context: ctx,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.phonelink_lock),
        title: const Text('Allow a device to sync?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('"${d.name}" on your network is asking for this PC\'s settings, '
                'including your PIA and IPTV logins.'),
            const SizedBox(height: 16),
            const Text('Only allow it if the phone shows this code:'),
            const SizedBox(height: 8),
            Center(child: Text(_fmt(d.code), style: Theme.of(ctx).textTheme.displaySmall?.copyWith(letterSpacing: 4))),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'deny'), child: const Text('Deny')),
          TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('Later')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'approve'), child: const Text('Allow')),
        ],
      ),
    );
    _showing = false;
    if (action != null) srv.decide(d, action);
    _check(); // another one waiting?
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

String _fmt(String code) => code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;

/// PC Settings section: server status and the list of phones.
class PcSyncSection extends StatelessWidget {
  const PcSyncSection({super.key});

  @override
  Widget build(BuildContext context) {
    final srv = AppController.instance.pcSync;
    if (srv == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: srv,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Android sync', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(srv.error ??
              (srv.running
                  ? 'Open the app on your Android device on the same Wi-Fi. It finds this PC by itself and '
                      'mirrors everything set here (VPN, playlist, guides, profiles and favorites). '
                      'Listening on ${srv.addrs.isEmpty ? 'port ${srv.port}' : srv.addrs.map((a) => '$a:${srv.port}').join(', ')}.'
                  : 'Sync is not running.')),
          const SizedBox(height: 8),
          if (srv.devices.isEmpty) const Text('No devices yet.'),
          for (final d in srv.devices)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                d.approved ? Icons.phone_android : (d.pending ? Icons.hourglass_top : Icons.block),
                color: d.approved ? Colors.green : (d.pending ? Colors.amber : theme.colorScheme.error),
              ),
              title: Text(d.name),
              subtitle: Text('${d.approved ? 'Allowed' : d.pending ? 'Waiting for approval' : 'Denied'} · code ${_fmt(d.code)}'),
              trailing: Wrap(
                spacing: 4,
                children: [
                  if (srv.restoreOptions[d.pub] != null)
                    TextButton.icon(
                      onPressed: () => _restore(context, d, srv.restoreOptions[d.pub]!),
                      icon: const Icon(Icons.settings_backup_restore),
                      label: const Text('Restore from device'),
                    ),
                  if (!d.approved) TextButton(onPressed: () => srv.decide(d, 'approve'), child: const Text('Allow')),
                  if (d.approved) TextButton(onPressed: () => srv.decide(d, 'deny'), child: const Text('Revoke')),
                  IconButton(tooltip: 'Remove', icon: const Icon(Icons.delete_outline), onPressed: () => srv.decide(d, 'forget')),
                ],
              ),
            ),
          const Divider(height: 40),
        ],
      ),
    );
  }
}

/// Offer the setups a device still holds; the chosen one replaces the PC's
/// settings and is sent to every device.
Future<void> _restore(BuildContext context, SyncDevice d, List<RestoreOption> options) async {
  final app = AppController.instance;
  final pick = await showDialog<RestoreOption>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text('Restore settings from "${d.name}"'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text('Currently on this PC: ${RestoreOption(app.settings.toSyncPayload().cast<String, dynamic>(), '').summary}'),
        ),
        for (final o in options)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, o),
            child: ListTile(
              leading: const Icon(Icons.settings_backup_restore),
              title: Text(o.summary),
              subtitle: Text('The device\'s setup ${o.when}'),
            ),
          ),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
      ],
    ),
  );
  if (pick == null || !context.mounted) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Replace this PC\'s settings?'),
      content: Text('${pick.summary}\n\nThis replaces the PC\'s playlist, profiles, favorites and guide settings, '
          'and sends them to all your devices.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Restore')),
      ],
    ),
  );
  if (ok == true) await app.adoptSettings(pick.payload);
}

/// Shows a warning whenever settings could not be saved to disk.
class SaveErrorBanner extends StatelessWidget {
  const SaveErrorBanner({super.key});

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        for (final e in [SettingsStore.saveError, WatchHistory.instance.saveError]) _banner(e),
      ]);

  Widget _banner(ValueNotifier<String?> error) => ValueListenableBuilder<String?>(
        valueListenable: error,
        builder: (context, err, _) => err == null
            ? const SizedBox.shrink()
            : MaterialBanner(
                backgroundColor: Theme.of(context).colorScheme.errorContainer,
                leading: const Icon(Icons.save_outlined),
                content: Text('$err\nChanges are kept while the app is open; they will be saved on the next change.'),
                actions: [TextButton(onPressed: () => error.value = null, child: const Text('Dismiss'))],
              ),
      );
}

/// Phone: status of the link to the PC (used on the start screen and in a dialog).
class PhoneSyncStatus extends StatelessWidget {
  const PhoneSyncStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final c = AppController.instance.phoneSync;
    if (c == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(c.status, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
          if (c.waitingApproval && c.code != null) ...[
            const SizedBox(height: 16),
            const Text('Check that your PC shows the same code, then click Allow there:'),
            const SizedBox(height: 8),
            Text(_fmt(c.code!), style: theme.textTheme.displayMedium?.copyWith(letterSpacing: 6)),
          ],
          if (c.lastSync != null) ...[
            const SizedBox(height: 8),
            Text('Last update from PC: ${hhmm(c.lastSync!)}', style: theme.textTheme.bodySmall),
          ],
          if (c.identityMismatch) ...[
            const SizedBox(height: 12),
            OutlinedButton(onPressed: c.resetPairing, child: const Text('Pair with this PC instead')),
          ],
        ],
      ),
    );
  }
}
