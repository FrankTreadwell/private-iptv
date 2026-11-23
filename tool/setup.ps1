# One-time project setup: generates the Flutter platform folders, patches them
# for this app, builds the native VPN core, and fetches packages.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

foreach ($t in 'flutter', 'go') {
    if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { throw "$t is not on PATH" }
}

if (-not (Test-Path 'windows') -or -not (Test-Path 'android')) {
    flutter create --project-name private_iptv --org com.privateiptv --platforms windows,android .
    if ($LASTEXITCODE -ne 0) { throw 'flutter create failed' }
    Remove-Item 'test\widget_test.dart' -ErrorAction SilentlyContinue  # template test references MyApp
}

# --- Android manifest: INTERNET permission + Android TV support ---
$manifest = 'android\app\src\main\AndroidManifest.xml'
$x = Get-Content $manifest -Raw
if ($x -notmatch 'android.permission.INTERNET') {
    $x = $x -replace '(<manifest[^>]*>)', "`$1`n    <uses-permission android:name=`"android.permission.INTERNET`"/>`n    <uses-feature android:name=`"android.software.leanback`" android:required=`"false`"/>`n    <uses-feature android:name=`"android.hardware.touchscreen`" android:required=`"false`"/>"
}
if ($x -notmatch 'LEANBACK_LAUNCHER') {
    $x = $x -replace '(<category android:name="android.intent.category.LAUNCHER"\s*/>)', "`$1`n                <category android:name=`"android.intent.category.LEANBACK_LAUNCHER`"/>"
}
Set-Content $manifest $x -Encoding utf8 -NoNewline

# --- Windows: bundle piacore.dll next to the exe ---
$cm = 'windows\CMakeLists.txt'
$c = Get-Content $cm -Raw
if ($c -notmatch 'piacore.dll') {
    $c += @'

# Private IPTV: Go VPN core
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../native/out/windows/piacore.dll"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
'@
    Set-Content $cm $c -Encoding utf8 -NoNewline
}

& (Join-Path $PSScriptRoot 'build_native.ps1')
flutter pub get
Write-Host "`nSetup complete. Run:  flutter run -d windows   or   flutter build apk --release"
