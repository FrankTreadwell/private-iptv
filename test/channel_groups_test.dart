import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/channel_groups.dart';
import 'package:private_iptv/core/m3u.dart';

void main() {
  test('US, UK, Canadian and Italian groups and Christmas are wanted', () {
    for (final g in ['US| NEWS ᴴᴰ/ᴿᴬᵂ ⁶⁰ᶠᵖˢ', 'US| ️HULU NETWORK ᴿᴬᵂ', 'UK| GENERAL ʰᵉᵛᶜ', 'CA| GENERAL FR', 'IT| SERIE A/B/C', 'us: Local', 'CS| CHRISTMAS ᴿᴬᵂ']) {
      expect(ChannelGroups.wanted(g), isTrue, reason: g);
    }
    for (final g in [
      'UK| UKRAINE HD/4K', 'CS| SPORT', 'AU| PRIME', 'ASIA| UK HEVC', 'ASIA| ENGLISH', 'AR| EGYPT +6H USA ⎋', '4K| UHD', '8K| SPORT ON AIR', 'IL| NEWS', //
    ]) {
      expect(ChannelGroups.wanted(g), isFalse, reason: g);
    }
  });

  Channel ch(int i, String name, String group) =>
      Channel(index: i, name: name, url: 'http://p.example/$i.ts', group: group, tvgId: 't$i', logo: 'l$i', userAgent: 'ua', referrer: 'r');

  test('other groups go; starred and assigned channels stay without their group', () {
    final star = ch(1, 'AU: Nine', 'AU| PRIME');
    final all = Playlist([ch(0, 'US: CNN', 'US| NEWS'), star, ch(2, 'AU: Ten', 'AU| PRIME'), ch(3, 'Loose', '')], epgUrls: ['http://g']);
    final f = ChannelGroups.filter(all, {star.favKey});
    expect(f.channels.map((c) => c.name), ['US: CNN', 'AU: Nine', 'Loose']);
    expect(f.groups, ['US| NEWS']);
    expect(f.epgUrls, ['http://g']);
    final c = f.channels[1];
    expect((c.index, c.url, c.logo, c.favKey, c.epgKey, c.userAgent, c.referrer), (star.index, star.url, star.logo, star.favKey, star.epgKey, 'ua', 'r'));
  });

  test('a provider without country codes keeps everything', () {
    final all = Playlist([ch(0, 'A', 'News'), ch(1, 'B', 'Sports')]);
    expect(identical(ChannelGroups.filter(all, {}), all), isTrue);
  });
}
