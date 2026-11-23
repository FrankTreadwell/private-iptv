# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Private IPTV: an IPTV player for Windows (portable 64-bit exe) and Android (phones and Android TV). It's a personal app for one user. **All streaming goes through an in-process PIA WireGuard tunnel; if the tunnel isn't verified up, nothing plays (fail-closed).** README.md explains the five enforcement layers. Don't add any code path that fetches playlist, logo, guide or stream data over the host network.

## Commands

New shells may not have Flutter on PATH. Prefix with:
`$env:Path = [Environment]::GetEnvironmentVariable('Path','User') + ';' + [Environment]::GetEnvironmentVariable('Path','Machine')`

- One-time setup (generates `windows/`/`android/`, patches them, builds the Go core, pub get): `.\tool\setup.ps1`
- Rebuild only the Go core: `.\tool\build_native.ps1` (`-WindowsOnly` / `-AndroidOnly`). Outputs: `native\out\windows\piacore.dll` (needs mingw-w64 `gcc`) and `android\app\src\main\jniLibs\<abi>\libpiacore.so` (needs the NDK). Rebuild after any change under `native/`.
- Dart tests: `flutter test`; a single file: `flutter test test/xtream_test.dart`; by name: `flutter test --plain-name "carry over"`
- Analyze: `flutter analyze`. The many `deprecated_member_use` infos about `package:flutter/material.dart` are expected; check only for `error -` / `warning -`.
- Go tests: `cd native; go test ./...` (packages `vpn`, `syncsvc`). `go run ./cmd/piacli` exercises the tunnel and gateway without Flutter (see README).
- Windows release: `flutter build windows --release` → `build\windows\x64\runner\Release\private_iptv.exe`. The build fails if that exe is running, so stop `private_iptv` first and restart it afterwards: it is the sync server for the phone and TV.
- Android release: `flutter build apk --release --split-per-abi`. The phone (Pixel 8) uses arm64-v8a; the TCL Google TV is 32-bit and uses **armeabi-v7a**. You can build just that one with `--target-platform android-arm`.
- adb isn't on PATH: `$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe`. The TV is reached over the network: `adb connect 10.0.0.68:5555`; it drops off when the TV sleeps. Package/activity: `com.privateiptv.private_iptv/.MainActivity`.

## Architecture

**Two layers joined by FFI.** Flutter/Dart (`lib/`) handles the UI and app logic. A Go c-shared library (`native/lib/main.go` exports `Pia*` / `Sync*` C functions) handles the VPN, the gateway, guide parsing and sync. Dart binds it in `lib/core/vpn_core.dart` (`VpnCore`, `SyncCore`), and calls that block run off the UI isolate via `Isolate.run`. Data crosses the boundary as JSON strings.

**Go core (`native/vpn`)**
- `pia.go`: login, server list, addKey (TLS pinned to the bundled PIA CA).
- `tunnel.go`: wireguard-go plus the gVisor netstack.
- `manager.go`: health monitoring and reconnects.
- `gateway.go`: a loopback HTTP server. Routes are `/g/<token>/…` (streams, with HLS rewriting in `hls.go`) and `/f/<token>/…` (fetches). It doubles as an authenticated forward proxy, which is mpv's `http-proxy`. While the tunnel is down it answers 503 with `X-Iptv-Gateway: down`. It keeps `user:pass@` from the original URL and turns it into Basic auth, and its default User-Agent is VLC's (providers block other clients; Dart's equivalent is `kPlayerUserAgent`).
- `epg.go`: a streaming XMLTV parser. It matches guide channels to playlist channels by tvg-id, then by normalized name, then by US call sign. Manual pins (`EpgMap`) take priority, and map-only sources are used for pinned channels only.

**Dart core (`lib/core`)**
- `app_controller.dart`: the `AppController.instance` singleton (a ChangeNotifier) that owns settings, VPN state, playlist, EPG, favorites and sync. Playlists load through `Xtream` (`xtream.dart`, via `player_api.php`) in provider-login mode or when a `get.php` link is detected; otherwise the M3U is downloaded through the gateway (`m3u.dart`).
- `settings_store.dart`: the `Settings` model and its persistence through `secure_blob.dart` (DPAPI file `%APPDATA%\PrivateIPTV\settings.bin` on Windows, Android Keystore on Android). Windows saves are serialized, retried, fall back to writing in place, keep a `.bak` copy and are verified by reading back. Failures appear in `SettingsStore.saveError` / `SaveErrorBanner`; never swallow save errors (a silent rename failure once lost the user's settings). Tests must set `debugSecureBlobPath`, never touch the real file.
- Favorites and guide pins are keyed by `Channel.favKey` (name + tvg-id, deliberately not the URL, because URLs contain the IPTV password). `favorites_carry_over.dart` re-matches them by name when a new playlist loads.

**PC ↔ Android sync (`native/syncsvc`, `lib/core/sync_controller.dart`)**
- The Windows app is the source of truth; phones and TVs have zero configuration. `PcSyncServer` serves sealed settings payloads and the finished guide (`/v1/epg`).
- Android's `PhoneSyncClient` finds the PC by UDP broadcast on port 47801, then long-polls HTTP on port 47800.
- Crypto: X25519 keys, HKDF, XChaCha20-Poly1305. The PC approves each device once (both screens show a 6-digit code), and the device pins the PC's key on first contact.
- On Android, `managedByPc` is true: settings-changing actions there are no-ops, and the UI hides settings.
- Devices upload a snapshot of their current and previous setup, so the PC can offer "Restore from device".
- `Settings.applySyncPayload` keeps a device's own PIA credentials if the incoming ones are empty. Fingerprints (vpn / playlist / guide) decide whether to reconnect, reload the playlist or reload the guide.

**UI (`lib/ui`)**
- `main.dart` routes the phone and TV to `SyncClientScreen` and Windows to `SetupScreen`.
- `player_screen.dart` uses media_kit (libmpv). On Android it uses `vo=mediacodec_embed` / `hwdec=mediacodec`, audio output `audiotrack`, the cache in RAM, and an adjustable audio delay. mpv properties are set in `_init`.
- **The TV is a first-class target.** Everything must work with a D-pad: focus highlighting is forced on TV (`Device.isTv`), Back at the root calls `Device.moveToBack()` instead of finishing the activity (finishing leaked Flutter engines), the player's key handling deliberately ignores goBack (PopScope owns Back), and the guide grid handles Up/Down itself. `Device` talks to `MainActivity.kt` over the `private_iptv/device` channel.

## Conventions

- `android/` and `windows/` are generated by `setup.ps1` and then patched; `MainActivity.kt` holds hand-written channels (`private_iptv/secure`, `private_iptv/device`). Don't regenerate over them.
- Display times through `hhmm()` in `epg.dart` (12-hour clock).
- Redact credentials in anything shown or logged (`redactUrl` in `epg.dart`).
