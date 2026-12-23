import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/gateway.dart';
import 'package:private_iptv/core/on_demand.dart';
import 'package:private_iptv/core/settings_store.dart';
import 'package:private_iptv/core/vpn_core.dart';
import 'package:private_iptv/ui/on_demand_section.dart';

void main() {
  final app = AppController.instance;
  const report = OnDemandReport(
      movies: OnDemandCount(titles: 12, categories: 3), series: OnDemandCount(titles: 4, categories: 1), fromApi: true);

  setUp(() {
    app.settings = Settings(source: PlaylistSource.login, iptvServer: 'http://p', iptvUser: 'u', iptvPass: 'p');
    app.vpn = VpnStatus.fromJson({'state': 'connected', 'healthy': true});
    app.gateway = const Gateway(1, 't');
  });
  tearDown(() {
    app.settings = Settings();
    app.vpn = VpnStatus.disconnected;
    app.gateway = null;
  });

  Future<void> show(WidgetTester t, Future<OnDemandReport> Function() check) => t.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: OnDemandSection(check: check, autofocus: true)))));

  testWidgets('works with a remote on a phone-sized screen and drops the answer when the login changes', (t) async {
    t.view.physicalSize = const Size(360, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    expect(app.vpnUp, isTrue);
    final answer = Completer<OnDemandReport>();
    var calls = 0;
    await show(t, () {
      calls++;
      return answer.future;
    });
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(find.text('Checking…'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.enter); // still focused, but doesn't start another
    await t.pump();
    expect(calls, 1);
    answer.complete(report);
    await t.pump();
    await t.pump();
    expect(find.text('Movies: 12 titles in 3 categories'), findsOneWidget);
    expect(find.text('TV shows: 4 titles in 1 category'), findsOneWidget);

    app.settings.iptvUser = 'other';
    app.notifyListeners();
    await t.pump();
    expect(find.textContaining('12 titles'), findsNothing);
  });

  testWidgets('disabled while the VPN is down', (t) async {
    app.vpn = VpnStatus.disconnected;
    var calls = 0;
    await show(t, () async {
      calls++;
      return report;
    });
    await t.tap(find.text('Check for movies and shows'));
    await t.pump();
    expect(calls, 0);
    expect(find.text('Available when the VPN is connected.'), findsOneWidget);
  });

  test('restricted profiles are refused', () {
    app.settings = Settings(profiles: [
      Profile(id: 'dad', name: 'Dad'),
      Profile(id: 'kid', name: 'Kid', kind: ProfileKind.restricted),
    ])
      ..activeProfileId = 'kid';
    expect(app.checkOnDemand(), throwsStateError);
  });
}
