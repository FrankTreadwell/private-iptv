import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'app_controller.dart';
import 'tmdb.dart';
import 'vod.dart';
import 'vod_library.dart';
import 'xtream.dart';

/// PC: every night at 1:30, looks for new movies and shows in the provider's
/// lists (which also saves them) and has TMDB asked about them, so phones and TVs stay up to date
/// even if nobody opens those sections here. A night that was missed (PC off
/// or asleep, VPN down, something playing) is made up for as soon as possible.
class DailyCheck {
  DailyCheck._();
  static final DailyCheck instance = DailyCheck._();

  static const hour = 1, minute = 30;
  static const _kinds = VodKind.values;

  final _app = AppController.instance;
  final _todo = <VodKind>{};
  DateTime? _slot; // the 1:30 that [_todo] is for
  DateTime? _done; // when the last complete check was made
  DateTime? _notBefore; // after a failure, or right after the start
  bool _busy = false;
  Timer? _timer;

  void start() {
    if (_app.managedByPc || _timer != null) return;
    _done = read();
    // Let the app connect and whoever opened it start watching first.
    _notBefore = now().add(const Duration(minutes: 5));
    // Checked every minute instead of one long timer: those stand still while
    // the PC sleeps, and the clock can change.
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => tick());
  }

  /// The latest 1:30 that has passed.
  static DateTime lastSlot(DateTime t) {
    final today = DateTime(t.year, t.month, t.day, hour, minute);
    return today.isAfter(t) ? DateTime(t.year, t.month, t.day - 1, hour, minute) : today;
  }

  @visibleForTesting
  Future<void> tick() async {
    final t = now(), slot = lastSlot(t);
    if (_busy || (_done != null && !_done!.isBefore(slot))) return;
    if (_notBefore != null && t.isBefore(_notBefore!)) return;
    // The account allows one connection, so never compete with a stream here.
    if (!_app.vpnUp || _app.busy || _app.resetting || (_app.isStreaming?.call() ?? false)) return;
    if (!TmdbGenres.instance.enabled || Xtream.of(_app.settings) == null) return;
    if (_slot != slot) {
      _slot = slot;
      _todo
        ..clear()
        ..addAll(_kinds);
    }
    _busy = true;
    try {
      for (final k in _todo.toList()) {
        if (await VodLibrary.instance.checkForNew(k)) _todo.remove(k);
      }
      if (_todo.isEmpty) {
        _done = t;
        save(t);
      } else {
        _notBefore = now().add(const Duration(minutes: 30)); // go easy on the provider
      }
    } finally {
      _busy = false;
    }
  }

  // Replaced in tests.
  @visibleForTesting
  DateTime Function() now = DateTime.now;
  @visibleForTesting
  DateTime? Function() read = _read;
  @visibleForTesting
  void Function(DateTime) save = _save;

  @visibleForTesting
  void reset({DateTime? done}) {
    _todo.clear();
    _slot = _notBefore = null;
    _done = done;
  }

  static File get _file => File('${Platform.environment['APPDATA']}\\PrivateIPTV\\vod_checked.txt');

  static DateTime? _read() {
    try {
      return DateTime.tryParse(_file.readAsStringSync().trim());
    } catch (_) {
      return null; // never checked
    }
  }

  static void _save(DateTime t) {
    try {
      _file.writeAsStringSync(t.toIso8601String());
    } catch (_) {
      // Only means one more check after a restart.
    }
  }
}
