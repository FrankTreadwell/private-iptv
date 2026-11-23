/// Builds loopback URLs for the Go gateway. The player and the app only ever
/// open these URLs; the gateway fetches upstream exclusively through the
/// WireGuard tunnel.
class Gateway {
  const Gateway(this.port, this.token);

  final int port;
  final String token;

  bool get isValid => port > 0 && token.isNotEmpty;

  /// For playback: HLS playlists are rewritten to keep every request in the gateway.
  String stream(String url) => _wrap('g', url);

  /// Raw fetch (M3U channel lists, logos).
  String fetch(String url) => _wrap('f', url);

  /// Forward-proxy URL handed to mpv as a second line of defence.
  String get proxyUrl => 'http://iptv:$token@127.0.0.1:$port';

  String _wrap(String kind, String url) {
    final u = Uri.parse(url.trim());
    if (u.scheme != 'http' && u.scheme != 'https') {
      throw UnsupportedError('Only http(s) streams can be routed through the VPN (got "${u.scheme}://")');
    }
    if (u.host.isEmpty) throw const FormatException('URL has no host');
    final host = u.host.contains(':') ? '[${u.host}]' : u.host;
    final hostPort = u.hasPort ? '$host:${u.port}' : host;
    // user:pass@ (already percent-encoded by Uri) is kept; the gateway turns it
    // into Basic auth on the upstream request.
    final auth = u.userInfo.isNotEmpty ? '${u.userInfo}@$hostPort' : hostPort;
    final path = u.path.isEmpty ? '/' : u.path; // Uri.path is already percent-encoded
    final q = u.hasQuery ? '?${u.query}' : '';
    return 'http://127.0.0.1:$port/$kind/$token/${u.scheme}/$auth$path$q';
  }

  static bool isRoutable(String url) {
    final s = url.trimLeft().toLowerCase();
    return s.startsWith('http://') || s.startsWith('https://');
  }
}

/// User agent for playlist/API/stream requests. Must match what IPTV panels
/// expect from a player; the Go gateway uses the same default.
const kPlayerUserAgent = 'VLC/3.0.21 LibVLC/3.0.21';

/// Non-200 answer from the IPTV provider (passed through the gateway).
class ProviderHttpException implements Exception {
  ProviderHttpException(this.status);
  final int status;

  @override
  String toString() => switch (status) {
        401 || 403 => 'HTTP $status from provider: access denied. Check the IPTV login; '
            'some providers also block VPN servers, so try another PIA region.',
        404 => 'HTTP 404 from provider: wrong server URL or playlist path.',
        884 => 'HTTP 884 from provider: it is blocking this request. '
            'If you used an M3U link, switch to "Provider login" with the same server, username and password. '
            'If it persists, try another PIA region (some providers block VPN servers).',
        _ => 'HTTP $status from provider',
      };
}
