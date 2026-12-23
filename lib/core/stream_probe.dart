import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'gateway.dart';

/// Explains why a stream didn't open. mpv only says "Failed to open", so this
/// asks for the same gateway URL once more and reads the answer. It never
/// touches the network directly: loopback only, proxies disabled. The result
/// contains no URL (stream URLs carry the IPTV password).
Future<String> explainStreamFailure(String gatewayUrl, {Duration timeout = const Duration(seconds: 30)}) async {
  final uri = Uri.parse(gatewayUrl);
  if (uri.host != '127.0.0.1') throw StateError('refusing non-gateway URL');
  final client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..userAgent = kPlayerUserAgent
    ..connectionTimeout = const Duration(seconds: 5);
  try {
    final resp = await (await client.getUrl(uri).timeout(timeout)).close().timeout(timeout);
    if (resp.headers.value('x-iptv-gateway') == 'down') return 'VPN is down — playback blocked';
    // The first chunk is enough; a working live stream would never end.
    final first = await resp.first.timeout(timeout, onTimeout: () => const []).catchError((_) => const <int>[]);
    if (resp.statusCode == 502) {
      // The gateway's own 502: upstream error via VPN: Get "<url>": <reason>
      final body = utf8.decode(first, allowMalformed: true).trim();
      const marker = 'upstream error via VPN: ';
      if (body.startsWith(marker)) {
        final i = body.lastIndexOf('": ');
        final reason = i < 0 ? '' : ' (${body.substring(i + 3)})';
        return "The provider's stream server can't be reached through the VPN$reason.";
      }
    }
    if (resp.statusCode ~/ 100 != 2) return 'The provider refused this stream. ${ProviderHttpException(resp.statusCode)}';
    if (first.isEmpty) return 'The provider accepted the request but sent no video.';
    final type = resp.headers.contentType?.mimeType ?? 'unknown type';
    return "The provider answered, but not with a stream that can be played ($type).";
  } on TimeoutException {
    return "The provider's stream server didn't answer.";
  } catch (_) {
    return "The stream couldn't be opened.";
  } finally {
    client.close(force: true);
  }
}
