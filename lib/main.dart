import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'core/app_controller.dart';
import 'core/device.dart';
import 'ui/route_rebuild.dart';
import 'ui/setup_screen.dart';
import 'ui/sync_client_screen.dart';
import 'ui/sync_ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await Device.init();
  if (Device.isTv) {
    // Flutter hides focus highlights on "touch" devices; a TV is driven by a
    // remote, so always show which item is selected.
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  }
  if (Platform.isAndroid) {
    // Logos are tiny; the default 100 MB decoded-image cache is far too much
    // for a TV with ~600 MB free.
    PaintingBinding.instance.imageCache
      ..maximumSizeBytes = 24 << 20
      ..maximumSize = 400;
  }
  await AppController.instance.init();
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
