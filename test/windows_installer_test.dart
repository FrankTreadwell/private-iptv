import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/updater.dart';

/// Windows PowerShell's Out-File writes UTF-16.
String _decode(List<int> b) => String.fromCharCodes(b.where((c) => c != 0));

void main() {
  test('the update helper really runs and replaces the app folder', () async {
    final dir = await Directory.systemTemp.createTemp('iptv_installer_test');
    addTearDown(() => dir.delete(recursive: true).catchError((_) => dir));
    final src = await Directory('${dir.path}\\src').create();
    final dest = await Directory('${dir.path}\\dest').create();
    // A harmless program stands in for the app: the helper starts it at the end.
    final whoami = File('${Platform.environment['SystemRoot']}\\System32\\whoami.exe');
    await whoami.copy('${src.path}\\private_iptv.exe');
    await whoami.copy('${dest.path}\\private_iptv.exe');
    await File('${src.path}\\new.txt').writeAsString('new');
    final zip = File('${dir.path}\\u.zip');
    final z = await Process.run('powershell.exe',
        ['-NoProfile', '-Command', "Compress-Archive -Path '${src.path}\\*' -DestinationPath '${zip.path}'"]);
    expect(z.exitCode, 0, reason: '${z.stderr}');

    await Updater.startWindowsInstaller(
        zip: zip, appDir: dest.path, exe: '${dest.path}\\private_iptv.exe', waitFor: 999999);

    final log = File('${dir.path}\\install.log');
    for (var i = 0; i < 60 && !await log.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    expect(await log.exists(), isTrue, reason: 'the helper never ran');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await File('${dest.path}\\new.txt').exists(), isTrue, reason: _decode(await log.readAsBytes()));
    await Future<void>.delayed(const Duration(seconds: 2)); // let it finish before cleanup
  }, skip: !Platform.isWindows, timeout: const Timeout(Duration(minutes: 1)));
}
