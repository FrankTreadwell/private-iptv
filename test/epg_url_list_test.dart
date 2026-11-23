import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/ui/epg_url_list.dart';

void main() {
  testWidgets('+ adds a row, remove drops it, value joins non-empty URLs', (t) async {
    final key = GlobalKey<EpgUrlListState>();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: EpgUrlList(key: key, initial: 'http://a/1.xml'))),
    ));
    expect(find.byType(TextFormField), findsOneWidget);

    await t.tap(find.text('Add EPG URL'));
    await t.pump();
    expect(find.byType(TextFormField), findsNWidgets(2));
    await t.enterText(find.byType(TextFormField).at(1), 'https://b/2.xml.gz');
    expect(key.currentState!.value, 'http://a/1.xml\nhttps://b/2.xml.gz');

    await t.tap(find.text('Add EPG URL')); // empty third row is ignored
    await t.pump();
    expect(key.currentState!.value, 'http://a/1.xml\nhttps://b/2.xml.gz');

    await t.tap(find.byTooltip('Remove').first);
    await t.pump();
    expect(find.byType(TextFormField), findsNWidgets(2));
    expect(key.currentState!.value, 'https://b/2.xml.gz');
  });

  testWidgets('starts from saved newline-separated URLs', (t) async {
    final key = GlobalKey<EpgUrlListState>();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: EpgUrlList(key: key, initial: 'http://a\nhttp://b'))),
    ));
    expect(find.byType(TextFormField), findsNWidgets(2));
    expect(key.currentState!.value, 'http://a\nhttp://b');
  });
}
