import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/device.dart';
import 'package:private_iptv/core/m3u.dart';
import 'package:private_iptv/core/secure_blob.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/ui/locals_screen.dart';

String? focused() => FocusManager.instance.primaryFocus?.debugLabel;

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('piptv_locals_tv');
    debugSecureBlobPath = '${dir.path}\\settings.bin'; // never the real file
    Device.isTv = true;
  });
  tearDown(() {
    final app = AppController.instance;
    app.playlist = null;
    app.settings = Settings();
    Device.isTv = false;
    debugSecureBlobPath = null;
    dir.deleteSync(recursive: true);
  });

  testWidgets('TV: arrows move card to card; select moves into the streams; Back leaves them', (t) async {
    final app = AppController.instance;
    app.settings = Settings()..localCities = ['nyc'];
    app.playlist = Playlist([
      Channel(index: 0, name: 'US: CBS 2 (WCBS) HD', url: 'http://p/1.ts'),
      Channel(index: 1, name: 'US: CBS 2 (WCBS) SD', url: 'http://p/2.ts'),
      Channel(index: 2, name: 'US: NBC 4 (WNBC)', url: 'http://p/3.ts'),
      Channel(index: 3, name: 'US: NBC 4 (WNBC) Backup', url: 'http://p/4.ts'),
    ]);

    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
    t.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute(builder: (_) => const LocalsScreen()));
    await t.pump();
    // Matching runs on a real isolate.
    for (var i = 0; i < 50 && find.text('CBS 2').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(find.text('CBS 2'), findsOneWidget);
    expect(find.text('NBC 4'), findsOneWidget);

    // The first card has the focus; Down goes to the next card, not a stream.
    expect(focused(), 'station card');
    final cbsCard = FocusManager.instance.primaryFocus;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    expect(focused(), 'station card');
    expect(FocusManager.instance.primaryFocus, isNot(cbsCard));
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, cbsCard);

    // Select: into the streams.
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(focused(), 'first stream');
    expect(find.text('Select to pick one of 2 streams'), findsOneWidget); // only on the closed NBC card

    // Back closes the streams and stays on this screen, on the card.
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Local stations'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, cbsCard);
    expect(find.text('Select to pick one of 2 streams'), findsNWidgets(2));

    // Back again leaves the screen.
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
  });
}
