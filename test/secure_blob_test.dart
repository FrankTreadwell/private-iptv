@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/secure_blob.dart';

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    // Never touch the real %APPDATA%\PrivateIPTV\settings.bin from tests.
    dir = Directory.systemTemp.createTempSync('piptv_blob');
    path = '${dir.path}\\settings.bin';
    debugSecureBlobPath = path;
  });

  tearDown(() {
    debugSecureBlobPath = null;
    dir.deleteSync(recursive: true);
  });

  test('DPAPI round-trip, file is not plaintext', () async {
    final blob = SecureBlob.instance;
    const secret = '{"pia_pass":"hunter2-ünïcode"}';
    await blob.write(secret);
    expect(await blob.read(), secret);
    expect(File(path).readAsStringSync(encoding: const SystemEncoding()).contains('hunter2'), isFalse);
  });

  test('saves even while the file is held open (used to fail silently)', () async {
    final blob = SecureBlob.instance;
    await blob.write('one');
    final holder = File(path).openSync(); // like antivirus or another reader
    try {
      await blob.write('two');
    } finally {
      holder.closeSync();
    }
    expect(await blob.read(), 'two');
    expect(File('$path.bak').existsSync(), isTrue); // previous good copy kept
  });

  test('overlapping saves all land, last one wins', () async {
    final blob = SecureBlob.instance;
    await Future.wait([for (var i = 0; i < 20; i++) blob.write('v$i')]);
    expect(await blob.read(), 'v19');
  });

  test('falls back to the backup if the main file is unreadable', () async {
    final blob = SecureBlob.instance;
    await blob.write('good');
    await blob.write('newer');
    File(path).writeAsStringSync('garbage');
    expect(await blob.read(), 'good');
  });
}
