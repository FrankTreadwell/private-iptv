import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/m3u.dart';

void main() {
  test('favorites survive a playlist reload and keep the order they were added', () {
    final app = AppController.instance;
    Playlist pl(String pass) => Playlist([
          Channel(index: 0, name: 'BBC One', url: 'http://p/live/u/$pass/1.ts', tvgId: 'bbc1'),
          Channel(index: 1, name: 'CNN', url: 'http://p/live/u/$pass/2.ts'),
          Channel(index: 2, name: 'ESPN', url: 'http://p/live/u/$pass/3.ts'),
        ]);
    app.playlist = pl('old');
    final ch = app.playlist!.channels;
    app.settings.favorites = [ch[2].favKey, ch[0].favKey, 'gone\u0001'];
    expect(app.isFavorite(ch[0]), isTrue);
    expect(app.isFavorite(ch[1]), isFalse);

    // Password change -> new stream URLs; favorites must still match.
    app.playlist = pl('new');
    expect(app.favoriteChannels.map((c) => c.name), ['ESPN', 'BBC One']);
    expect(app.favoriteChannels.first.url, contains('/new/'));
    app.playlist = null;
    app.settings.favorites = [];
  });
}
