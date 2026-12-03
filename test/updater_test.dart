import 'dart:ffi' show Abi;

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/updater.dart';

void main() {
  test('compares versions numerically', () {
    expect(compareVersions('1.10.0', '1.9.3'), 1);
    expect(compareVersions('1.2.0', '1.2.0'), 0);
    expect(compareVersions('v1.2.1', '1.2.0'), 1);
    expect(compareVersions('1.2', '1.2.0'), 0);
    expect(compareVersions('1.2.0-beta', '1.2.0'), 0);
    expect(compareVersions('0.9.9', '1.0.0'), -1);
  });

  test('picks the asset for each device', () {
    expect(assetForPlatform(windows: true, android: false, abi: Abi.windowsX64), kWindowsAsset);
    expect(assetForPlatform(windows: false, android: true, abi: Abi.androidArm64), kAndroidArm64Asset);
    // The TCL TV runs 32-bit.
    expect(assetForPlatform(windows: false, android: true, abi: Abi.androidArm), kAndroidArmAsset);
    expect(assetForPlatform(windows: false, android: true, abi: Abi.androidX64), isNull);
    expect(assetForPlatform(windows: false, android: false, abi: Abi.linuxX64), isNull);
  });

  test('parses latest.json as the workflow writes it', () {
    final m = ReleaseManifest.parse('''
{
  "assets": {
    "PrivateIPTV-android-arm64-v8a.apk": 51234567,
    "PrivateIPTV-android-armeabi-v7a.apk": 49000000,
    "PrivateIPTV-windows-x64.zip": 40111222,
    "SHA256SUMS.txt": 300
  },
  "version": "1.3.0"
}''');
    expect(m.version, '1.3.0');
    expect(m.sizes[kWindowsAsset], 40111222);
    expect(m.downloadUrl(kAndroidArmAsset),
        'https://github.com/$kUpdateRepo/releases/download/v1.3.0/PrivateIPTV-android-armeabi-v7a.apk');
    expect(() => ReleaseManifest.parse('{"version":"latest"}'), throwsFormatException);
  });

  test('local builds are not release builds', () {
    expect(kAppVersion, isEmpty);
    expect(Updater.instance.isReleaseBuild, isFalse);
  });
}
