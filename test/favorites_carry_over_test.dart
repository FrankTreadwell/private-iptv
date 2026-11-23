import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/favorites_carry_over.dart';
import 'package:private_iptv/core/m3u.dart';
import 'package:private_iptv/core/settings_store.dart';

Channel ch(String name, [String id = '']) => Channel(index: 0, name: name, url: 'http://x/$name', tvgId: id);

void main() {
  const pin = GuideMapping(url: 'https://guide/x.xml', id: 'PBS.us', name: 'PBS');

  test('same names, different tvg-ids: favorites and pins move over in order', () {
    final old = [ch('PBS NATURE', 'old.1'), ch('FOX ᴿᴬᵂ', 'old.2'), ch('CNN', 'old.3')];
    final favs = [for (final c in old) c.favKey];
    final maps = {old[0].favKey: pin};
    final fresh = [ch('CNN', 'new.3'), ch('PBS NATURE', 'new.1'), ch('FOX ᴿᴬᵂ')];

    expect(carryOverFavorites(fresh, favs, maps), isTrue);
    expect(favs, [fresh[1].favKey, fresh[2].favKey, fresh[0].favKey]);
    expect(maps, {fresh[1].favKey: pin});
  });

  test('loose match ignores case, spacing and superscript tags', () {
    final favs = [ch('Fox  ᴿᴬᵂ', 'a').favKey];
    final fresh = [ch('FOX', 'b')];
    carryOverFavorites(fresh, favs, {});
    expect(favs, [fresh[0].favKey]);
  });

  test('exact name wins over a loose match', () {
    final favs = [ch('FOX ᴿᴬᵂ', 'a').favKey];
    final fresh = [ch('FOX', 'b'), ch('FOX ᴿᴬᵂ', 'c')];
    carryOverFavorites(fresh, favs, {});
    expect(favs, [fresh[1].favKey]);
  });

  test('unmatched favorites are kept for switching back; exact matches untouched', () {
    final keep = ch('GONE', 'g').favKey;
    final same = ch('CNN', 'c').favKey;
    final favs = [keep, same];
    expect(carryOverFavorites([ch('CNN', 'c')], favs, {}), isFalse);
    expect(favs, [keep, same]);
  });
}
