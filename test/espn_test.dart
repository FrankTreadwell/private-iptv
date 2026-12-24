import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/espn.dart';
import 'package:private_iptv/core/sports.dart';

void main() {
  test('every league\'s scoreboard may be fetched directly', () {
    for (final l in kLeagues) {
      expect(isEspnScoreboard(Uri.parse(l.scoreboardUrl(DateTime(2026, 12, 23)))), isTrue, reason: l.path);
    }
  });

  test('anything else is refused before a connection is made', () async {
    const path = 'apis/site/v2/sports/basketball/nba/scoreboard';
    for (final u in [
      'http://site.api.espn.com/$path',
      'https://site.api.espn.com:8443/$path',
      'https://u:p@site.api.espn.com/$path',
      'https://site.api.espn.com.example.com/$path',
      'https://example.com/$path',
      'https://site.api.espn.com/other',
      'https://a.espncdn.com/i/teamlogos/nba/500/bos.png',
      'http://provider.example/player_api.php?username=u&password=p',
    ]) {
      await expectLater(fetchScoreboard(u), throwsStateError, reason: u);
    }
  });
}
