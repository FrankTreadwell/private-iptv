import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'core/app_controller.dart';
import 'core/daily_check.dart';
import 'core/device.dart';
import 'core/updater.dart';
import 'ui/live_player.dart';
import 'ui/route_rebuild.dart';
import 'ui/setup_screen.dart';
import 'ui/sync_client_screen.dart';
import 'ui/sync_ui.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await Device.init();
  if (Device.isTv) {
    // Flutter hides focus highlights on "touch" devices; a TV is driven by a
    // remote, so always show which item is selected.
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  }
  if (Platform.isAndroid) {
    // The default 100 MB decoded-image cache is far too much for a TV with
    // ~600 MB free. Logos are tiny; a screen of posters is about 15 MB.
    PaintingBinding.instance.imageCache
      ..maximumSizeBytes = 40 << 20
      ..maximumSize = 400;
  }
  LivePlayer.init();
  await AppController.instance.init();
  if (Platform.isWindows) {
    // Closing the window sends the app to the tray (windows/runner/flutter_window.cpp);
    // it keeps running so the phone and TV keep syncing. Stop video meanwhile.
    const window = MethodChannel('private_iptv/window');
    // --tray (Startup shortcut) starts with the window hidden.
    var hidden = args.contains('--tray');
    Updater.instance.windowHidden = hidden;
    window.setMethodCallHandler((call) async {
      if (call.method == 'hidden') {
        hidden = true;
        Updater.instance.windowHidden = true;
        await LivePlayer.stopAllForTray();
        // A downloaded update installs while nobody is watching.
        await Updater.instance.installIfIdle();
      }
      if (call.method == 'shown') {
        hidden = false;
        Updater.instance.windowHidden = false;
        await LivePlayer.resumeAfterTray();
      }
    });
    // A new phone/TV asking to pair needs the PC's approval: say so from the
    // tray, since the approval dialog is in the hidden window.
    final sync = AppController.instance.pcSync;
    var asked = <String>{};
    sync?.addListener(() {
      final now = {for (final d in sync.pending) d.pub};
      final fresh = sync.pending.where((d) => !asked.contains(d.pub)).toList();
      asked = now;
      if (!hidden || fresh.isEmpty) return;
      window.invokeMethod('notify', {
        'title': 'A device wants to sync',
        'text': '${fresh.first.name} is asking for your settings. Click to open Private IPTV and approve it.',
      }).catchError((_) {});
    });
  }
  Updater.instance.start();
  if (Platform.isWindows) DailyCheck.instance.start();
  runApp(const PrivateIptvApp());
}

class PrivateIptvApp extends StatelessWidget {
  const PrivateIptvApp({super.key});

  @override
  Widget build(BuildContext context) {
    final phone = AppController.instance.managedByPc;
    return MaterialApp(
      title: 'Private IPTV',
      debugShowCheckedModeBanner: false,
      navigatorKey: rootNavigatorKey,
      navigatorObservers: [appRouteObserver],
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: Colors.teal,
        visualDensity: VisualDensity.compact,
        // TV remotes: the focused item must be obvious from across the room.
        focusColor: Colors.tealAccent.withValues(alpha: 0.28),
        listTileTheme: ListTileThemeData(selectedTileColor: Colors.teal.withValues(alpha: 0.18)),
      ),
      // PC: approval prompts for phones can appear over any screen.
      builder: (context, child) => SyncApprovalWatcher(child: child ?? const SizedBox.shrink()),
      // Phone: zero configuration, settings come from the PC.
      home: phone ? const SyncClientScreen() : const SetupScreen(autoConnect: true),
    );
  }
}
