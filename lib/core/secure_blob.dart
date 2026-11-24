import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// Tests only: keep test writes away from the real settings file.
String? debugSecureBlobPath;

/// Stores one string encrypted at rest:
///  - Windows: DPAPI (CryptProtectData, current-user scope) in %APPDATA%\PrivateIPTV\settings.bin
///  - Android: AES-GCM with an Android Keystore key (see MainActivity.kt)
abstract class SecureBlob {
  static final SecureBlob instance = Platform.isWindows ? _WindowsDpapi() : _AndroidKeystore();

  Future<String?> read();
  Future<void> write(String? value);
}

class _AndroidKeystore implements SecureBlob {
  static const _ch = MethodChannel('private_iptv/secure');

  @override
  Future<String?> read() => _ch.invokeMethod<String>('read');

  @override
  Future<void> write(String? value) => _ch.invokeMethod<void>('write', {'value': value});
}

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _CryptC = Int32 Function(
    Pointer<_DataBlob>, Pointer<Utf16>, Pointer<_DataBlob>, Pointer<Void>, Pointer<Void>, Uint32, Pointer<_DataBlob>);
typedef _CryptD = int Function(
    Pointer<_DataBlob>, Pointer<Utf16>, Pointer<_DataBlob>, Pointer<Void>, Pointer<Void>, int, Pointer<_DataBlob>);
typedef _CryptUnC = Int32 Function(
    Pointer<_DataBlob>, Pointer<Pointer<Utf16>>, Pointer<_DataBlob>, Pointer<Void>, Pointer<Void>, Uint32, Pointer<_DataBlob>);
typedef _CryptUnD = int Function(
    Pointer<_DataBlob>, Pointer<Pointer<Utf16>>, Pointer<_DataBlob>, Pointer<Void>, Pointer<Void>, int, Pointer<_DataBlob>);
typedef _LocalFreeC = Pointer<Void> Function(Pointer<Void>);

class _WindowsDpapi implements SecureBlob {
  static const _uiForbidden = 0x1; // CRYPTPROTECT_UI_FORBIDDEN
  late final _crypt32 = DynamicLibrary.open('crypt32.dll');
  late final _kernel32 = DynamicLibrary.open('kernel32.dll');
  late final _protect = _crypt32.lookupFunction<_CryptC, _CryptD>('CryptProtectData');
  late final _unprotect = _crypt32.lookupFunction<_CryptUnC, _CryptUnD>('CryptUnprotectData');
  late final _localFree = _kernel32.lookupFunction<_LocalFreeC, _LocalFreeC>('LocalFree');

  File get _file {
    final p = debugSecureBlobPath;
    if (p != null) return File(p);
    // Under `flutter test`, refuse the real file: a test that saved settings
    // without setting debugSecureBlobPath once wiped the user's setup.
    if (Platform.environment['FLUTTER_TEST'] == 'true') {
      throw StateError('tests must set debugSecureBlobPath; refusing to touch the real settings file');
    }
    return File('${Platform.environment['APPDATA']}\\PrivateIPTV\\settings.bin');
  }

  Uint8List _run(Uint8List input, bool encrypt) {
    final inBlob = calloc<_DataBlob>();
    final outBlob = calloc<_DataBlob>();
    final buf = calloc<Uint8>(input.isEmpty ? 1 : input.length);
    try {
      buf.asTypedList(input.length).setAll(0, input);
      inBlob.ref
        ..cbData = input.length
        ..pbData = buf;
      final ok = encrypt
          ? _protect(inBlob, nullptr, nullptr, nullptr, nullptr, _uiForbidden, outBlob)
          : _unprotect(inBlob, nullptr, nullptr, nullptr, nullptr, _uiForbidden, outBlob);
      if (ok == 0) throw StateError('DPAPI ${encrypt ? 'encrypt' : 'decrypt'} failed');
      final out = Uint8List.fromList(outBlob.ref.pbData.asTypedList(outBlob.ref.cbData));
      _localFree(outBlob.ref.pbData.cast());
      return out;
    } finally {
      calloc.free(buf);
      calloc.free(inBlob);
      calloc.free(outBlob);
    }
  }

  File get _backup => File('${_file.path}.bak');

  @override
  Future<String?> read() async {
    for (final f in [_file, _backup]) {
      // Fall back to the backup if the main file is missing or unreadable.
      try {
        if (await f.exists()) return utf8.decode(_run(await f.readAsBytes(), false));
      } catch (_) {}
    }
    return null;
  }

  /// Saves are serialized: overlapping writes used to race on the temp file.
  Future<void> _queue = Future.value();

  @override
  Future<void> write(String? value) {
    final next = _queue.then((_) => _write(value));
    _queue = next.catchError((_) {}); // keep the queue alive after a failure
    return next;
  }

  Future<void> _write(String? value) async {
    final f = _file;
    if (value == null) {
      if (await f.exists()) await f.delete();
      return;
    }
    await f.parent.create(recursive: true);
    final data = _run(Uint8List.fromList(utf8.encode(value)), true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(data, flush: true);
    // Keep the previous good file as a backup.
    try {
      if (await f.exists()) await f.copy(_backup.path);
    } catch (_) {}
    // Windows refuses to rename over a file that anything has open (another
    // reader, antivirus scanning the fresh file…), with "Access is denied".
    // That used to lose saves silently. Retry, then write in place.
    Object? lastErr;
    for (var attempt = 0; attempt < 12; attempt++) {
      try {
        await tmp.rename(f.path);
        lastErr = null;
        break;
      } on FileSystemException catch (e) {
        lastErr = e;
        await Future<void>.delayed(Duration(milliseconds: 50 * (attempt + 1)));
      }
    }
    if (lastErr != null) {
      await f.writeAsBytes(data, flush: true); // throws if this fails too
      try {
        await tmp.delete();
      } catch (_) {}
    }
    // Verify: what is on disk must decrypt to what we meant to save.
    if (utf8.decode(_run(await f.readAsBytes(), false)) != value) {
      throw StateError('settings file did not verify after saving');
    }
  }
}
