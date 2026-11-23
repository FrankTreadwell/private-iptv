import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/epg.dart';
import 'package:private_iptv/core/guide_finder.dart';
import 'package:private_iptv/core/m3u.dart';

void main() {
  test('cleanChannelName strips provider prefix and RAW tag', () {
    expect(cleanChannelName('PRIME: PBS ANTIQUES ROADSHOW ᴿᴬᵂ'), 'PBS ANTIQUES ROADSHOW');
    expect(cleanChannelName('AT&T: BBC AMERICA ᴿᴬᵂ'), 'BBC AMERICA');
    expect(cleanChannelName('CNN'), 'CNN');
  });

  const guide = [
    GuideChannel('a', ['Antiques Roadshow']),
    GuideChannel('b', ['PBS Antiques Roadshow']),
    GuideChannel('c', ['WNET-DT (PBS) New York, NY']),
    GuideChannel('d', ['WNJN-DT PBS NJ']),
    GuideChannel('e', ['BBC America']),
    GuideChannel('f', ['BBC America East']),
    GuideChannel('g', ['Cartoon Network']),
    GuideChannel('WNET', ['WNETDT', 'PUBLIC BROADCASTING SERVICE', '13.1']), // real i.mjh.nz/PBS format
  ];

  test('ranking and confident matches', () {
    expect(rankGuideChannels('PRIME: PBS ANTIQUES ROADSHOW ᴿᴬᵂ', guide).first.$1.id, 'b');
    expect(confidentMatch('PRIME: PBS ANTIQUES ROADSHOW ᴿᴬᵂ', guide)?.id, 'b');
    // Call sign decides between two PBS stations.
    expect(confidentMatch('TV: NEW YORK, NY WNJN PBS 50 A3 HD NEW YORK', guide)?.id, 'd');
    expect(confidentMatch('TV: NEW YORK, NY WNET PBS 13 A3 HD NEW YORK', guide)?.id, 'c'); // more words in common
    expect(confidentMatch('TV: NEW YORK, NY WNET PBS 13 A3 HD NEW YORK', guide.where((g) => g.id != 'c').toList())?.id, 'WNET');
    // "East" is noise, so these two tie -> no automatic guess.
    expect(confidentMatch('AT&T: BBC AMERICA ᴿᴬᵂ', guide), isNull);
    expect(confidentMatch('ESPN', guide), isNull);
    expect(rankGuideChannels('x', guide, query: 'cartoon').single.$1.id, 'g');
  });

  test('request carries pins and map-only sources', () {
    final c = Channel(index: 0, name: 'PRIME: PBS NATURE ᴿᴬᵂ', url: 'http://x');
    final req = jsonDecode(Epg.buildRequest(['http://p', 'http://pub'], [c],
        maps: [(key: c.epgKey, url: 'http://pub', id: 'nature')], mapOnly: ['http://pub'])) as Map<String, dynamic>;
    expect(req['maps'], [
      {'k': c.epgKey, 'url': 'http://pub', 'id': 'nature'}
    ]);
    expect(req['mapOnly'], ['http://pub']);
  });
}
