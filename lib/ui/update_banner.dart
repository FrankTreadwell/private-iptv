import 'dart:io';

import 'package:flutter/material.dart';

import '../core/epg.dart';
import '../core/updater.dart';

/// Main screen: a newer release is downloading / ready to install.
/// Release builds only; dev builds see it in Settings.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final u = Updater.instance;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        if (!u.isReleaseBuild || u.dismissed) return const SizedBox.shrink();
        final v = u.latest?.version;
        final String text;
        final actions = <Widget>[];
        switch (u.stage) {
          case UpdateStage.downloading:
            text = 'Downloading update $v… ${((u.progress ?? 0) * 100).round()}%';
          case UpdateStage.installing:
            text = Platform.isWindows ? 'Installing update $v; the app restarts in a moment…' : 'Installing update $v…';
          case UpdateStage.ready:
            text = u.error ?? 'Update $v is ready (you have ${u.currentVersion}).'
                '${Platform.isWindows ? ' Installing restarts the app.' : ''}';
            actions.addAll([
              TextButton(onPressed: () => u.install(), child: Text(Platform.isWindows ? 'Restart and update' : 'Install')),
              TextButton(onPressed: () => u..dismissed = true..notifyListeners(), child: const Text('Later')),
            ]);
          default:
            return const SizedBox.shrink();
        }
        return MaterialBanner(
          leading: const Icon(Icons.system_update),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(text),
              if (u.stage == UpdateStage.downloading) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(value: u.progress),
              ],
            ],
          ),
          actions: actions.isEmpty ? [const SizedBox.shrink()] : actions,
        );
      },
    );
  }
}

/// PC Settings: version, last check, manual check / install.
class UpdateSection extends StatelessWidget {
  const UpdateSection({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final u = Updater.instance;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final latest = u.latest?.version;
        final busy = u.stage == UpdateStage.checking || u.stage == UpdateStage.downloading || u.stage == UpdateStage.installing;
        final status = switch (u.stage) {
          UpdateStage.checking => 'Checking GitHub…',
          UpdateStage.downloading => 'Downloading $latest… ${((u.progress ?? 0) * 100).round()}%',
          UpdateStage.installing => 'Installing $latest…',
          _ when latest == null => 'Not checked yet (checks run through the VPN when it connects, then every 6 hours).',
          _ when u.updateAvailable => 'Latest release: $latest.',
          _ => 'Up to date (latest release: $latest).',
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Software update', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text('This version: ${u.currentVersion}. $status'
                '${u.lastCheck != null ? ' Last checked ${hhmm(u.lastCheck!)}.' : ''}'),
            if (!u.isReleaseBuild)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('This is a local build, so it never updates itself. Installing a release replaces it.'),
              ),
            const Text('New versions install by themselves while the app is in the tray; '
                'phones and TVs fetch their own copy.'),
            if (u.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(u.error!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            if (u.stage == UpdateStage.downloading) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: u.progress),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: busy ? null : () => u.check(userAsked: true),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Check now'),
                ),
                if (u.updateAvailable && u.stage == UpdateStage.idle)
                  FilledButton.icon(
                    onPressed: () => u.download(),
                    icon: const Icon(Icons.download),
                    label: Text('Download $latest'),
                  ),
                if (u.stage == UpdateStage.ready)
                  FilledButton.icon(
                    onPressed: () => u.install(),
                    icon: const Icon(Icons.system_update),
                    label: Text('Restart and install $latest'),
                  ),
              ],
            ),
            const Divider(height: 40),
          ],
        );
      },
    );
  }
}
