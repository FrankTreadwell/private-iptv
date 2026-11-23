import 'dart:io';

import 'package:flutter/services.dart';

/// Platform facts the UI adapts to (TV remote navigation, low-memory player).
class Device {
  static const _ch = MethodChannel('private_iptv/device');

  /// Android TV / Google TV (remote control, no touch).
  static bool isTv = false;

  /// e.g. "TCL Smart TV Pro" or "Google Pixel 8"; shown on the PC when pairing.
  static String model = '';

  static Future<void> init() async {
    if (!Platform.isAndroid) return;
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('info');
      isTv = m?['tv'] == true;
      model = m?['model'] as String? ?? '';
    } catch (_) {}
  }

  /// Android: Back on the app's first screen hides the app instead of closing
  /// it, so reopening is instant and nothing is reloaded.
  static Future<void> moveToBack() async {
    try {
      await _ch.invokeMethod<bool>('moveToBack');
    } catch (_) {
      await SystemNavigator.pop();
    }
  }
}
