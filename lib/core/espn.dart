import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The one thing the app fetches outside the VPN: ESPN's public scoreboard.
/// ESPN answers VPN servers with 403, and the user chose to ask it directly.
/// The requests hold only a league and a date. Everything else (streams,
/// playlists, guides, logos, team logos included) goes through the gateway;
/// don't use this for anything else, and don't widen [isEspnScoreboard].
bool isEspnScoreboard(Uri u) =>
    u.scheme == 'https' &&
    u.host == 'site.api.espn.com' &&
    u.port == 443 &&
    u.userInfo.isEmpty &&
    u.path.startsWith('/apis/site/v2/sports/') &&
    u.path.endsWith('/scoreboard');

class EspnException implements Exception {
  EspnException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Gets a scoreboard over the normal internet connection. Refuses any other
/// address and never follows redirects (they could lead elsewhere).
Future<String> fetchScoreboard(String url, {Duration timeout = const Duration(seconds: 20)}) async {
  final uri = Uri.parse(url);
  if (!isEspnScoreboard(uri)) throw StateError('only ESPN scoreboards may be fetched outside the VPN');
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..userAgent = 'Mozilla/5.0'
    ..connectionTimeout = const Duration(seconds: 8);
  try {
    return await () async {
      final req = await client.getUrl(uri);
      req.followRedirects = false;
      final resp = await req.close();
      if (resp.statusCode != 200) throw EspnException('ESPN refused the request (HTTP ${resp.statusCode}).');
      return resp.transform(const Utf8Decoder(allowMalformed: true)).join();
    }()
        .timeout(timeout);
  } on TimeoutException {
    throw EspnException('ESPN didn\'t answer in time.');
  } on IOException {
    throw EspnException('ESPN can\'t be reached. Check the internet connection.');
  } finally {
    client.close(force: true);
  }
}
