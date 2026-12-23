import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_controller.dart';
import 'gateway.dart';

/// Version of this build. Release builds get it from the release workflow
/// (`--dart-define=APP_VERSION=1.2.3`); local builds leave it empty and never
/// update themselves (they only show what the latest release is).
const kAppVersion = String.fromEnvironment('APP_VERSION');

/// Public GitHub repo whose releases carry the builds (.github/workflows/release.yml).
const kUpdateRepo = 'FrankTreadwell/private-iptv';

/// Release asset names. The workflow uploads exactly these.
const kManifestAsset = 'latest.json';
const kWindowsAsset = 'PrivateIPTV-windows-x64.zip';
const kAndroidArm64Asset = 'PrivateIPTV-android-arm64-v8a.apk';
const kAndroidArmAsset = 'PrivateIPTV-android-armeabi-v7a.apk';

/// Compares dotted versions numerically ("1.10.0" > "1.9.3"). Anything after
/// "-" or "+" is ignored.
int compareVersions(String a, String b) {
  List<int> parts(String v) =>
      v.trim().replaceFirst(RegExp('^v'), '').split(RegExp('[-+]')).first.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < 3; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d.sign;
  }
  return 0;
}

/// The asset this device installs, or null where updates aren't supported.
String? assetForPlatform({required bool windows, required bool android, required Abi abi}) {
  if (windows) return abi == Abi.windowsX64 ? kWindowsAsset : null;
  if (android) {
    return switch (abi) {
      Abi.androidArm64 => kAndroidArm64Asset,
      Abi.androidArm => kAndroidArmAsset, // the 32-bit TCL TV
      _ => null,
    };
  }
  return null;
}

/// `latest.json` published with every release.
class ReleaseManifest {
  ReleaseManifest(this.version, this.sizes);

  final String version;

  /// Asset name -> size in bytes.
  final Map<String, int> sizes;

  static ReleaseManifest parse(String json) {
    final m = jsonDecode(json) as Map<String, dynamic>;
    final v = (m['version'] as String? ?? '').trim();
    if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(v)) throw FormatException('bad version "$v" in $kManifestAsset');
    final sizes = <String, int>{};
    (m['assets'] as Map<String, dynamic>? ?? const {}).forEach((k, s) {
      if (s is int) sizes[k] = s;
    });
    return ReleaseManifest(v, sizes);
  }

  String downloadUrl(String asset) => 'https://github.com/$kUpdateRepo/releases/download/v$version/$asset';
}

enum UpdateStage { idle, checking, downloading, ready, installing }

/// Checks GitHub for a newer release, downloads it through the VPN gateway
/// (like every other fetch, nothing goes over the host network) and installs it:
/// Windows replaces the app folder from a helper script and restarts;
/// Android hands the APK to the system package installer.
class Updater extends ChangeNotifier {
  Updater._();
  static final Updater instance = Updater._();

  static const _device = MethodChannel('private_iptv/device');
  static const _window = MethodChannel('private_iptv/window');

  /// Release builds update themselves; local (dev) builds only report.
  bool get isReleaseBuild => kAppVersion.isNotEmpty;
  String get currentVersion => isReleaseBuild ? kAppVersion : 'dev build';

  UpdateStage stage = UpdateStage.idle;
  ReleaseManifest? latest;
  DateTime? lastCheck;
  String? error;

  /// 0..1 while downloading.
  double? progress;

  /// A finished, size-checked download of [latest].
  File? downloaded;

  /// PC: the window is in the tray, so it's safe to restart without asking.
  bool windowHidden = false;

  bool dismissed = false;

  final String? _asset =
      assetForPlatform(windows: Platform.isWindows, android: Platform.isAndroid, abi: Abi.current());

  bool get supported => _asset != null;

  /// A release newer than this build exists (dev builds: any release).
  bool get updateAvailable =>
      latest != null && _asset != null && latest!.sizes.containsKey(_asset) &&
      (!isReleaseBuild || compareVersions(latest!.version, kAppVersion) > 0);

  Timer? _timer;
  bool _wasUp = false;
  bool _started = false;

  void start() {
    if (_started || !supported) return;
    _started = true;
    final app = AppController.instance;
    app.addListener(() {
      final up = app.vpnUp;
      if (up && !_wasUp) unawaited(check());
      _wasUp = up;
    });
    _timer = Timer.periodic(const Duration(hours: 6), (_) => check());
    if (Platform.isAndroid) {
      _device.setMethodCallHandler((call) async {
        if (call.method == 'installFailed') {
          final m = (call.arguments as Map?) ?? const {};
          await reportInstallFailure(m['message'] as String?, aborted: m['aborted'] == true);
        }
      });
      if (isReleaseBuild) unawaited(_installLeftover());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<Directory> _dir() async {
    final base = Platform.isAndroid
        ? (await _device.invokeMethod<String>('updateDir'))!
        : '${Directory.systemTemp.path}${Platform.pathSeparator}PrivateIPTV-update';
    return Directory(base).create(recursive: true);
  }

  String _fileName(String version) => 'v$version-$_asset';

  /// Android: an update downloaded last time but not installed yet goes in
  /// now, before anything plays. Old files are cleaned up.
  Future<void> _installLeftover() async {
    try {
      final dir = await _dir();
      File? best;
      String? bestV;
      await for (final f in dir.list()) {
        if (f is! File) continue;
        final name = f.uri.pathSegments.last;
        final m = RegExp(r'^v(\d+\.\d+\.\d+)-').firstMatch(name);
        if (m == null || !name.endsWith(_asset!)) {
          await f.delete().catchError((_) => f);
          continue;
        }
        final v = m.group(1)!;
        if (compareVersions(v, kAppVersion) <= 0) {
          await f.delete().catchError((_) => f);
        } else if (bestV == null || compareVersions(v, bestV) > 0) {
          best = f;
          bestV = v;
        }
      }
      if (best == null) return;
      latest = ReleaseManifest(bestV!, {_asset!: await best.length()});
      downloaded = best;
      stage = UpdateStage.ready;
      notifyListeners();
      await install();
    } catch (_) {}
  }

  /// Looks for a newer release; release builds then download it, and the PC
  /// installs it straight away when its window is in the tray.
  Future<void> check({bool userAsked = false}) async {
    if (stage == UpdateStage.checking || stage == UpdateStage.downloading || stage == UpdateStage.installing) return;
    final gw = AppController.instance.gateway;
    if (gw == null || !AppController.instance.vpnUp) {
      if (userAsked) {
        error = 'VPN is not connected; updates are downloaded through it too.';
        notifyListeners();
      }
      return;
    }
    stage = UpdateStage.checking;
    error = null;
    notifyListeners();
    try {
      final url = 'https://github.com/$kUpdateRepo/releases/latest/download/$kManifestAsset';
      final body = await AppController.fetchViaVpn(gw.fetch(url));
      latest = ReleaseManifest.parse(utf8.decode(body));
      lastCheck = DateTime.now();
      stage = downloaded != null && _sameVersion(downloaded!) ? UpdateStage.ready : UpdateStage.idle;
    } catch (e) {
      stage = UpdateStage.idle;
      error = e is ProviderHttpException && e.status == 404
          ? 'No release has been published yet.'
          : 'Update check failed: $e';
      notifyListeners();
      return;
    }
    notifyListeners();
    if (updateAvailable && isReleaseBuild && stage != UpdateStage.ready) {
      await download();
    }
    await installIfIdle();
  }

  /// PC in the tray: install without asking, once per version (if that try
  /// failed, the banner offers it again instead of looping on every restart).
  Future<void> installIfIdle() async {
    if (!Platform.isWindows || !windowHidden || stage != UpdateStage.ready || !isReleaseBuild) return;
    final v = latest?.version;
    if (v == null) return;
    final marker = File('${(await _dir()).path}\\attempted.txt');
    if (await marker.exists() && (await marker.readAsString()).trim() == v) return;
    await marker.writeAsString(v);
    await install();
  }

  bool _sameVersion(File f) => latest != null && f.path.endsWith(_fileName(latest!.version));

  Future<void> download() async {
    final rel = latest;
    final gw = AppController.instance.gateway;
    if (rel == null || _asset == null || gw == null) return;
    final expected = rel.sizes[_asset];
    stage = UpdateStage.downloading;
    progress = 0;
    error = null;
    notifyListeners();
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..userAgent = kPlayerUserAgent
      ..connectionTimeout = const Duration(seconds: 10);
    File? part;
    try {
      final dir = await _dir();
      final dest = File('${dir.path}${Platform.pathSeparator}${_fileName(rel.version)}');
      part = File('${dest.path}.part');
      final uri = Uri.parse(gw.fetch(rel.downloadUrl(_asset)));
      if (uri.host != '127.0.0.1') throw StateError('refusing non-gateway URL');
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 30));
      final resp = await req.close().timeout(const Duration(seconds: 60));
      if (resp.statusCode == 503 && resp.headers.value('x-iptv-gateway') == 'down') {
        throw StateError('VPN is down — download blocked');
      }
      if (resp.statusCode != 200) throw ProviderHttpException(resp.statusCode);
      final total = expected ?? resp.contentLength;
      final sink = part.openWrite();
      var got = 0;
      try {
        // A stalled transfer (tunnel dropped mid-way) fails instead of hanging.
        await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) {
            final p = got / total;
            if (p - (progress ?? 0) >= 0.01 || got == total) {
              progress = p.clamp(0, 1);
              notifyListeners();
            }
          }
        }
      } finally {
        await sink.close();
      }
      if (expected != null && got != expected) throw StateError('download incomplete ($got of $expected bytes)');
      await _checkMagic(part);
      if (await dest.exists()) await dest.delete();
      downloaded = await part.rename(dest.path);
      stage = UpdateStage.ready;
      progress = null;
      dismissed = false;
    } catch (e) {
      stage = UpdateStage.idle;
      progress = null;
      error = 'Update download failed: $e';
      if (part != null) await part.delete().catchError((_) => part!);
    } finally {
      client.close(force: true);
    }
    notifyListeners();
  }

  /// Both the Windows zip and an APK are zip files.
  static Future<void> _checkMagic(File f) async {
    final raf = await f.open();
    try {
      final b = await raf.read(2);
      if (b.length < 2 || b[0] != 0x50 || b[1] != 0x4B) throw StateError('downloaded file is not a valid package');
    } finally {
      await raf.close();
    }
  }

  Future<void> install() async {
    final f = downloaded;
    if (f == null || stage == UpdateStage.installing) return;
    stage = UpdateStage.installing;
    error = null;
    notifyListeners();
    try {
      if (Platform.isWindows) {
        await _installWindows(f);
      } else if (Platform.isAndroid) {
        // The system shows its own "Update this app?" prompt unless Android
        // lets this app update itself silently (Android 12+, after the first
        // in-app update). On success Android stops this process.
        await _device.invokeMethod<bool>('installApk', {'path': f.path});
        stage = UpdateStage.ready;
      }
    } catch (e) {
      stage = UpdateStage.ready;
      error = 'Install failed: ${e is PlatformException ? e.message : e}';
    }
    notifyListeners();
  }

  /// Called by MainActivity when the package installer reports a failure.
  /// [aborted] means the user said no; the file is kept for next time. Any
  /// other failure (e.g. signed with a different key) drops the file so the
  /// app doesn't retry it on every start.
  Future<void> reportInstallFailure(String? message, {required bool aborted}) async {
    if (!aborted && downloaded != null) {
      await downloaded!.delete().catchError((_) => downloaded!);
      downloaded = null;
    }
    stage = downloaded != null ? UpdateStage.ready : UpdateStage.idle;
    error = aborted ? null : 'Install failed: ${message ?? 'unknown error'}';
    notifyListeners();
  }

  /// A separate PowerShell script waits for this process to exit, unpacks the
  /// zip over the app folder and starts the app again (in the tray if it was
  /// there). Settings live in %APPDATA%, outside the app folder.
  Future<void> _installWindows(File zip) async {
    final exe = Platform.resolvedExecutable;
    final appDir = File(exe).parent.path;
    final helper = await startWindowsInstaller(zip: zip, appDir: appDir, exe: exe, waitFor: pid, tray: windowHidden);
    try {
      await _window.invokeMethod<void>('quit');
    } catch (_) {
      // Still running, so nothing may be replaced later behind our back.
      helper.kill();
      rethrow;
    }
  }

  /// Starts the helper script; it outlives this process. Don't use
  /// ProcessStartMode.detached: without a console powershell.exe exits before
  /// running the script, and the app would quit and never come back.
  @visibleForTesting
  static Future<Process> startWindowsInstaller({
    required File zip,
    required String appDir,
    required String exe,
    required int waitFor,
    bool tray = false,
  }) async {
    final script = File('${zip.parent.path}\\install.ps1');
    await script.writeAsString(windowsInstallScript);
    return Process.start('powershell.exe', [
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', script.path,
      '-ProcId', '$waitFor', '-Zip', zip.path, '-Dest', appDir, '-Exe', exe,
      if (tray) '-Tray',
    ]);
  }
}

/// Runs after the app has exited. Logs to install.log next to the zip.
const windowsInstallScript = r'''
param([int]$ProcId, [string]$Zip, [string]$Dest, [string]$Exe, [switch]$Tray)
$ErrorActionPreference = 'Stop'
$work = Split-Path -Parent $Zip
$log = Join-Path $work 'install.log'
try {
    $p = Get-Process -Id $ProcId -ErrorAction SilentlyContinue
    if ($p -and -not $p.WaitForExit(60000)) { throw 'the app did not exit' }
    $stage = Join-Path $work 'staged'
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    # Not Expand-Archive: which version loads depends on the PC (PowerShell 7).
    # The folder must exist first: with a short TEMP path (C:\Users\LONGNA~1)
    # .NET can only then expand it, and otherwise refuses to unpack into it.
    New-Item -ItemType Directory $stage | Out-Null
    $stage = [IO.Path]::GetFullPath($stage)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($Zip, $stage)
    if (-not (Test-Path (Join-Path $stage 'private_iptv.exe'))) { throw 'the update has no private_iptv.exe' }
    # Files can stay locked for a moment after exit; robocopy retries.
    robocopy $stage $Dest /E /R:20 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "copy failed (robocopy $LASTEXITCODE)" }
    Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $Zip -Force -ErrorAction SilentlyContinue
    "$(Get-Date -Format s) updated $Dest from $Zip" | Out-File $log -Append
} catch {
    "$(Get-Date -Format s) update failed: $_" | Out-File $log -Append
}
if ($Tray) { Start-Process -FilePath $Exe -ArgumentList '--tray' -WorkingDirectory $Dest }
else { Start-Process -FilePath $Exe -WorkingDirectory $Dest }
''';
