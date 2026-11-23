import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/gateway.dart';
import 'package:private_iptv/core/m3u.dart';

void main() {
  test('parses extended M3U', () {
    const src = '﻿#EXTM3U\r\n'
        '#EXTINF:-1 tvg-id="bbc1" tvg-logo="http://l/x.png" group-title="UK, News",BBC One\r\n'
        '#EXTVLCOPT:http-user-agent=VLC/3.0\n'
        'http://p.example/live/1.ts\n'
        '#EXTGRP:Sports\n'
        '#EXTINF:-1,\n'
        'https://p.example/2.m3u8\n'
        'udp://@239.0.0.1:1234\n';
    final pl = parseM3u(src);
    expect(pl.channels.length, 3);
    final a = pl.channels[0];
    expect(a.name, 'BBC One');
    expect(a.group, 'UK, News');
    expect(a.tvgId, 'bbc1');
    expect(a.logo, 'http://l/x.png');
    expect(a.userAgent, 'VLC/3.0');
    expect(pl.channels[1].group, 'Sports');
    expect(pl.channels[1].name, 'https://p.example/2.m3u8');
    expect(Gateway.isRoutable(pl.channels[2].url), isFalse);
    expect(pl.groups, ['UK, News', 'Sports']);
  });

  test('gateway wraps URLs onto loopback only', () {
    const gw = Gateway(4321, 'tok');
    expect(gw.stream('https://cdn.example.com:8443/a/b%20c.m3u8?x=1&y=2'),
        'http://127.0.0.1:4321/g/tok/https/cdn.example.com:8443/a/b%20c.m3u8?x=1&y=2');
    expect(gw.fetch('http://h.example'), 'http://127.0.0.1:4321/f/tok/http/h.example/');
    expect(() => gw.stream('rtmp://x/y'), throwsUnsupportedError);
    expect(gw.proxyUrl, 'http://iptv:tok@127.0.0.1:4321');
  });
}
