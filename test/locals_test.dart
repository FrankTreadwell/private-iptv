import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/locals.dart';
import 'package:private_iptv/core/secure_blob.dart';
import 'package:private_iptv/core/settings_store.dart';

int st(String id) => kLocalStations.indexWhere((s) => s.id == id);

/// Which station (id) each name goes to, or null.
List<String?> match(List<String> names, {List<String>? groups, List<String>? ids}) {
  final m = matchLocals(names, groups ?? List.filled(names.length, ''), ids ?? List.filled(names.length, ''));
  return [
    for (var i = 0; i < names.length; i++)
      () {
        for (var s = 0; s < kLocalStations.length; s++) {
          if (m.stations[s].contains(i)) return kLocalStations[s].id;
        }
        return null;
      }(),
  ];
}

void main() {
  test('data: unique ids and call signs, markets exist', () {
    final ids = <String>{};
    for (final s in kLocalStations) {
      expect(ids.add(s.id), isTrue, reason: 'duplicate ${s.id}');
      expect(localCityById(s.market), isNotNull, reason: s.id);
    }
    expect(kLocalCities.map((c) => c.id).toSet().length, kLocalCities.length);
  });

  test('words split letters from digits', () {
    expect(localWords('US: PIX11 HD'), ['us', 'pix', '11', 'hd']);
    expect(localWords('6ABC'), ['6', 'abc']);
    expect(localWords('MSG+'), ['msg', 'plus']);
    expect(localWords('UniMás'), ['unimas']);
  });

  test('matches by call sign, alias, and network + city', () {
    expect(
      match([
        'US: CBS 2 (WCBS) HD',
        'US: WABC-DT',
        'US| PIX11',
        'News 12 New Jersey',
        'US: NEWS12 NJ HD',
        'News 12 Long Island',
        'US: ABC 7 NEW YORK',
        'NBC 10 Philadelphia',
        'US: 6ABC',
        'NBC Sports Boston',
        'NBC10 Boston',
        'US: NESN+',
        'US: MSG',
        'US: YES',
        'Spectrum News NY1',
        'TV: NEW YORK, NY WNET PBS 13',
        'US: NEWS 12 NEW YORK',
        'US: New Jersey 12 News',
        'NJ News 12 HD',
        'Long Island News 12',
      ]),
      ['WCBS', 'WABC', 'WPIX', 'nyc:News 12 New Jersey', 'nyc:News 12 New Jersey', 'nyc:News 12 Long Island', 'WABC', 'WCAU', 'WPVI',
        'bos:NBC Sports Boston', 'WBTS', 'bos:NESN', 'nyc:MSG', 'nyc:YES Network', 'nyc:Spectrum News NY1',
        'WNET', 'nyc:News 12 New York', 'nyc:News 12 New Jersey', 'nyc:News 12 New Jersey', 'nyc:News 12 Long Island'],
    );
  });

  test('uses the group for the city and the tvg-id for the call sign', () {
    expect(match(['FOX', 'CBS HD', 'Local 4'], groups: ['US | New York Locals', 'Chicago', ''], ids: ['', '', 'WDIV.us']),
        ['WNYW', 'WBBM', 'WDIV']);
  });

  test('leaves out national channels, radio, events and look-alikes', () {
    expect(
      match([
        'US: ABC',
        'FOX News',
        'CBS Sports Network',
        'FOX Sports 1 New York', // not the station
        'WGN America',
        'KYW Newsradio',
        'Knicks vs Celtics (New York)',
        'King of the Hill 24/7',
        'AU: 9News Sydney',
        'WRC+ Rally',
        'YES Movies',
        'TV: BINGHAMTON, NY WSKG PBS', // another state's station
        'US: CW 23 BUFFALO NY (WNLO)',
        'TV: SYRACUSE, NY ABC',
      ]),
      List.filled(14, null),
    );
    expect(match(['KING 5 Seattle', 'US: KING NBC']), ['KING', 'KING']);
  });

  test('channels that only mention a city are kept aside', () {
    final m = matchLocals(['New York Racing 24/7', 'Philly Local Weather', 'NY Fun'], ['', '', ''], ['', '', '']);
    expect(m.mentions['nyc'], [0]);
    expect(m.mentions['phl'], [1]);
  });

  test('radius: New York reaches News 12 New Jersey, not Philadelphia', () {
    final ny = stationsNear(['nyc'], 30).single.$2.map((i) => kLocalStations[i].id).toList();
    expect(ny, containsAll(['WCBS', 'WNYW', 'nyc:News 12 New Jersey', 'nyc:News 12 Westchester']));
    expect(ny, isNot(contains('KYW')));
    expect(ny, isNot(contains('nyc:News 12 Connecticut'))); // Norwalk is ~43 mi out
    // Broadcast first, by channel number.
    expect(ny.indexOf('WCBS'), lessThan(ny.indexOf('WNBC')));
    expect(ny.indexOf('WMBC'), lessThan(ny.indexOf('nyc:News 12 New Jersey')));

    final phl = stationsNear(['phl'], 30).single.$2.map((i) => kLocalStations[i].id).toList();
    expect(phl, containsAll(['KYW', 'WPVI', 'WNJT', 'phl:NBC Sports Philadelphia']));
    expect(phl, isNot(contains('WCBS')));

    // Edison is ~27 mi from Trenton and ~19 mi from Newark.
    expect(stationsNear(['trenton'], 30).single.$2.map((i) => kLocalStations[i].id), contains('nyc:News 12 New Jersey'));
    expect(stationsNear(['newark'], 30).single.$2.map((i) => kLocalStations[i].id), contains('nyc:News 12 New Jersey'));
    expect(stationsNear(['nyc'], 50).single.$2.map((i) => kLocalStations[i].id), contains('nyc:News 12 Connecticut'));
  });

  test('several cities: each station listed once, under the closest', () {
    final r = stationsNear(['nyc', 'newark'], 30);
    final all = [for (final (_, l) in r) ...l];
    expect(all.toSet().length, all.length);
    final newark = r[1].$2.map((i) => kLocalStations[i].id);
    expect(newark, contains('WNJN')); // Montclair is closer to Newark
    expect(r[0].$2.map((i) => kLocalStations[i].id), contains('WCBS'));
  });

  test('cities and radius are kept on this device only', () async {
    final dir = await Directory.systemTemp.createTemp('locals_test');
    debugSecureBlobPath = '${dir.path}\\settings.bin'; // never the real file
    addTearDown(() async {
      debugSecureBlobPath = null;
      await dir.delete(recursive: true);
    });
    final s = Settings()
      ..localCities = ['nyc', 'phl']
      ..localRadius = 50;
    await SettingsStore.saveQuietly(s);
    final back = await SettingsStore.load();
    expect(back.localCities, ['nyc', 'phl']);
    expect(back.localRadius, 50);
    expect(s.toSyncPayload().containsKey('local_cities'), isFalse);
    final copy = Settings()..copyDeviceLocalFrom(s);
    expect(copy.localCities, ['nyc', 'phl']);
  });
}
