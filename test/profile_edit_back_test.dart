import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/m3u.dart';
import 'package:private_iptv/core/secure_blob.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/ui/profiles_screen.dart';

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('piptv_profile_edit');
    debugSecureBlobPath = '${dir.path}\\settings.bin'; // never the real file
  });
  tearDown(() {
    final app = AppController.instance;
    app.playlist = null;
    app.settings = Settings();
    debugSecureBlobPath = null;
    dir.deleteSync(recursive: true);
  });

  testWidgets('channels assigned with Done are kept when leaving the profile with Back', (t) async {
    final app = AppController.instance;
    app.settings = Settings(profiles: [
      Profile(id: 'dad', name: 'Dad'),
      Profile(id: 'kid', name: 'Kid', kind: ProfileKind.restricted),
    ])
      ..activeProfileId = 'dad';
    app.playlist = Playlist([
      Channel(index: 0, name: 'CNN', url: 'http://p/1.ts', group: 'News'),
      Channel(index: 1, name: 'Nick', url: 'http://p/2.ts', group: 'Kids'),
    ]);

    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
    t.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute(builder: (_) => const ProfilesScreen()));
    await t.pumpAndSettle();

    await t.tap(find.text('Kid'));
    await t.pumpAndSettle();
    await t.tap(find.text('Channels this profile can watch'));
    await t.pumpAndSettle();
    await t.tap(find.text('Channels (0)'));
    await t.pumpAndSettle();
    await t.tap(find.text('Nick'));
    await t.pump();
    await t.tap(find.text('Done'));
    await t.pumpAndSettle();
    expect(find.text('Edit profile'), findsOneWidget);

    await t.pageBack(); // the app bar's back arrow, not Save
    await t.pumpAndSettle();
    expect(find.text('Profiles'), findsOneWidget);
    expect(app.settings.profileById('kid')!.allowedChannels, ['Nick\u0001']);
  }, skip: !Platform.isWindows);
}
