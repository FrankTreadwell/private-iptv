import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/stream_probe.dart';

void main() {
  Future<String> explain(int status, String body) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) {
      r.response
        ..statusCode = status
        ..write(body)
        ..close();
    });
    try {
      return await explainStreamFailure('http://127.0.0.1:${server.port}/g/t/http/p.example/live/bob/secret/1.ts');
    } finally {
      await server.close(force: true);
    }
  }

  test('reports the provider status', () async {
    expect(await explain(403, 'no'), contains('HTTP 403'));
    expect(await explain(458, ''), contains('HTTP 458'));
  });

  test('reports an empty answer', () async {
    expect(await explain(200, ''), contains('sent no video'));
  });

  test('gateway errors keep the reason but not the URL', () async {
    final s = await explain(502, 'upstream error via VPN: Get "http://p.example/live/bob/secret/1.ts": dial tcp: no such host\n');
    expect(s, contains('no such host'));
    expect(s, isNot(contains('secret')));
  });

  test('refuses anything but the gateway', () {
    expect(explainStreamFailure('http://p.example/1.ts'), throwsStateError);
  });
}
