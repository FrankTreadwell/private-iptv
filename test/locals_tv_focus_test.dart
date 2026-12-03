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
      // Seven CBS streams with names of different widths (they used to wrap
      // as chips, and Down jumped to the next card after a few).
      for (var i = 0; i < 7; i++) Channel(index: i, name: 'US: CBS 2 (WCBS) ${'x' * (i * 7 % 30)} $i', url: 'http://p/$i.ts'),
      Channel(index: 7, name: 'US: NBC 4 (WNBC)', url: 'http://p/7.ts'),
      Channel(index: 8, name: 'US: NBC 4 (WNBC) Backup', url: 'http://p/8.ts'),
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

    // Down walks every stream, in order.
    for (var j = 2; j <= 7; j++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      expect(focused(), 'stream $j');
    }
    // Up walks back; Up on the first stream returns to the card.
    for (var j = 6; j >= 1; j--) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      expect(focused(), j == 1 ? 'first stream' : 'stream $j');
    }
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, cbsCard);
    expect(find.text('Select to pick one of 7 streams'), findsOneWidget); // closed again

    // Down past the last stream moves on to the next card (and closes this one).
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    for (var j = 0; j < 7; j++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
    }
    expect(focused(), 'station card');
    expect(FocusManager.instance.primaryFocus, isNot(cbsCard));
    expect(find.text('Select to pick one of 7 streams'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, cbsCard);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(focused(), 'first stream');

    // Back closes the streams and stays on this screen, on the card.
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Local stations'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, cbsCard);
    expect(find.text('Select to pick one of 7 streams'), findsOneWidget);

    // Back again leaves the screen.
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
  });
}
