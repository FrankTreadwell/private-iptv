# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Private IPTV: an IPTV player for Windows (portable 64-bit exe) and Android (phones and Android TV). It's a personal app for one user. **All streaming goes through an in-process PIA WireGuard tunnel; if the tunnel isn't verified up, nothing plays (fail-closed).** README.md explains the five enforcement layers. Don't add any code path that fetches playlist, logo, guide or stream data over the host network. The one exception, chosen by the user, is ESPN's public scoreboard for the Sports page (`lib/core/espn.dart`), because ESPN answers VPN servers with 403; team logos still go through the tunnel.

## Before starting any feature: back up the real settings

The user's real setup (PIA login, playlist, profiles, favorites, guide pins, sync key) lives in `%APPDATA%\PrivateIPTV\settings.bin` plus `settings.bin.bak`. Once, a test overwrote both and wiped it. **Before changing any code for a feature or fix, copy both files into a new timestamped folder**, and say where they went:

```powershell
$d = "$env:USERPROFILE\PrivateIPTV-backups\$(Get-Date -Format yyyyMMdd-HHmmss)"; New-Item -ItemType Directory -Force $d | Out-Null; Copy-Item "$env:APPDATA\PrivateIPTV\settings.bin*" $d; Get-ChildItem $d
```

- Use a new folder every time and never overwrite or delete earlier backups. The files stay DPAPI-encrypted for this Windows user, so don't decrypt them or print their contents.
- To restore: stop `private_iptv`, copy `settings.bin` (and `settings.bin.bak`) from the chosen backup folder back to `%APPDATA%\PrivateIPTV\`, then start the app again. Do this only when the user asks.
- This covers the PC only. The phone and TV keep their own copy in the Android Keystore, and the PC can get it back with "Restore from device".
- Tests never use the real file: set `debugSecureBlobPath` to a temp file (`SecureBlob` throws under `flutter test` without it).

## Commands

New shells may not have Flutter on PATH. Prefix with:
`$env:Path = [Environment]::GetEnvironmentVariable('Path','User') + ';' + [Environment]::GetEnvironmentVariable('Path','Machine')`

- One-time setup (generates `windows/`/`android/`, patches them, builds the Go core, pub get): `.\tool\setup.ps1`
- Rebuild only the Go core: `.\tool\build_native.ps1` (`-WindowsOnly` / `-AndroidOnly`). Outputs: `native\out\windows\piacore.dll` (needs mingw-w64 `gcc`) and `android\app\src\main\jniLibs\<abi>\libpiacore.so` (needs the NDK). Rebuild after any change under `native/`.
- Dart tests: `flutter test`; a single file: `flutter test test/xtream_test.dart`; by name: `flutter test --plain-name "carry over"`
- Analyze: `flutter analyze`. The many `deprecated_member_use` infos about `package:flutter/material.dart` are expected; check only for `error -` / `warning -`.
- Go tests: `cd native; go test ./...` (packages `vpn`, `syncsvc`). `go run ./cmd/piacli` exercises the tunnel and gateway without Flutter (see README).
- Windows release: `flutter build windows --release` → `build\windows\x64\runner\Release\private_iptv.exe`. The build fails if that exe is running, so stop `private_iptv` first and restart it afterwards: it is the sync server for the phone and TV. Closing its window doesn't stop it: it goes to the system tray and keeps syncing (tray menu → Quit ends it; launching the exe again brings the existing copy back; `--tray` starts it hidden). The tray code is hand-written in `windows/runner/flutter_window.cpp` and `main.cpp`, and it talks to Dart over `private_iptv/window` (video stops while hidden).
- Android release: `flutter build apk --release --split-per-abi`. The phone (Pixel 8) uses arm64-v8a; the TCL Google TV is 32-bit and uses **armeabi-v7a**. You can build just that one with `--target-platform android-arm`.
- Releases: `.\tool\release.ps1 1.2.0` tags and pushes; `.github/workflows/release.yml` builds and publishes to GitHub releases. The apps update from there (`lib/core/updater.dart`, through the tunnel gateway). Asset names in the workflow must match the `k*Asset` constants in `updater.dart`. Only builds that have `--dart-define=APP_VERSION` update themselves. The APKs must be signed with the same key as the installed apps (`ANDROID_KEYSTORE_B64` secret = `%USERPROFILE%\.android\debug.keystore`).
- adb isn't on PATH: `$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe`. The TV is reached over the network: `adb connect 10.0.0.68:5555`; it drops off when the TV sleeps. Package/activity: `com.privateiptv.private_iptv/.MainActivity`.

## Architecture

**Two layers joined by FFI.** Flutter/Dart (`lib/`) handles the UI and app logic. A Go c-shared library (`native/lib/main.go` exports `Pia*` / `Sync*` C functions) handles the VPN, the gateway, guide parsing and sync. Dart binds it in `lib/core/vpn_core.dart` (`VpnCore`, `SyncCore`), and calls that block run off the UI isolate via `Isolate.run`. Data crosses the boundary as JSON strings.

**Go core (`native/vpn`)**
- `pia.go`: login, server list, addKey (TLS pinned to the bundled PIA CA).
- `tunnel.go`: wireguard-go plus the gVisor netstack.
- `manager.go`: health monitoring and reconnects.
- `gateway.go`: a loopback HTTP server. Routes are `/g/<token>/…` (streams, with HLS rewriting in `hls.go`) and `/f/<token>/…` (fetches). It doubles as an authenticated forward proxy, which is mpv's `http-proxy`. While the tunnel is down it answers 503 with `X-Iptv-Gateway: down`. It keeps `user:pass@` from the original URL and turns it into Basic auth, and its default User-Agent is VLC's (providers block other clients; Dart's equivalent is `kPlayerUserAgent`).
- `vod.go`: a streaming parser for the provider's movie/series lists (50,000+ titles), exported as `PiaVodCatalog`. Errors never include the URL (it holds the password).
- `epg.go`: a streaming XMLTV parser. It matches guide channels to playlist channels by tvg-id, then by normalized name, then by US call sign. Manual pins (`EpgMap`) take priority, and map-only sources are used for pinned channels only.

**Dart core (`lib/core`)**
- `app_controller.dart`: the `AppController.instance` singleton (a ChangeNotifier) that owns settings, VPN state, playlist, EPG, favorites and sync. Playlists load through `Xtream` (`xtream.dart`, via `player_api.php`) in provider-login mode or when a `get.php` link is detected; otherwise the M3U is downloaded through the gateway (`m3u.dart`). `channel_groups.dart` then drops every group that isn't US, UK, CA or IT by its name's prefix (or "CS| CHRISTMAS"); starred and individually assigned channels from other groups stay, without their group.
- `settings_store.dart`: the `Settings` model and its persistence through `secure_blob.dart` (DPAPI file `%APPDATA%\PrivateIPTV\settings.bin` on Windows, Android Keystore on Android). Windows saves are serialized, retried, fall back to writing in place, keep a `.bak` copy and are verified by reading back. Failures appear in `SettingsStore.saveError` / `SaveErrorBanner`; never swallow save errors (a silent rename failure once lost the user's settings). Tests must set `debugSecureBlobPath`, never touch the real file.
- Profiles (`profiles.dart`): `Settings.profiles` always holds at least one admin. Admin profiles see every channel and can manage settings (`AppController.canManage`, PC only); restricted profiles see only their `allowedGroups`/`allowedChannels`. Every UI list comes from `AppController.visiblePlaylist`, never `playlist` directly. Each profile has its own favorites (`Settings.favorites` is the active profile's). `activeProfileId` is device-local, never synced. Phones/TVs star channels through `FavOp`s queued in `pendingFavOps`, sent in the sealed snapshot (`PhoneSyncClient.pushNow`), applied once by the PC and acknowledged via `fav_ops_applied`. Guide pins stay shared across profiles.
- Login changes while running: `AppController.resetConnections` stops all streams, drops the tunnel, connects a fresh one (another PIA server if the region has one) and reloads the channels; players resume by themselves. It runs when the PC changes the login, when a phone/TV receives a new one, and from the "Reset connection" buttons. `_vpnApplied`/`_playlistApplied` record what is actually in use, so a change arriving while busy is applied afterwards (it used to be dropped, leaving the TV on the old login). Screens hold channel lists with old URLs: play only through `LivePlayer.open(channel)`, which looks up the current URL.
- On demand: `vod.dart` (models, search, details parsing), `vod_library.dart` (`VodLibrary.instance`: when a section is first opened its list comes from the file saved last time, `vod_store.dart`, and is downloaded again in the background if older than 12 hours; `VodScreen` holds an updated list back while somebody is among the posters. Raise `VodStore.format` when the saved fields or the language/genre/merging rules change, or devices keep showing the old result). Only admin profiles get the sections (`VodLibrary.available`). `vod_languages.dart` leaves only English, Italian and Japanese anime (and no recorded sports games), going by category names and the country at the end of show names (the provider sends no language); "Show all languages" in the category list turns it off per device. `vod_genres.dart` replaces the provider's categories with genres (Italian ones stay as they are): shows bring a genre text, movies get theirs from `tmdb.dart`, which looks up each TMDB number (again after 150 days, or 14 for titles released in the last six months), only on the PC, through the gateway, with the key from Settings (`Settings.tmdbKey`, never synced), which also hides movies made in other languages (`VodGenres.withTmdb`), and keeps the answers in `movie_genres.json` for at most six months (TMDB's rule). The same lookup brings release dates, ratings and vote counts, for shows too (kept under negative numbers), used by `VodSort`. `daily_check.dart` (PC) downloads both lists every night at 1:30 AM to find new titles; it waits while something plays on the PC, makes up for missed nights, and notes the last run in `vod_checked.txt`. `vod_versions.dart` strips the provider's labels from titles (`VodItem.title`; `name` stays as sent) and joins the copies of a title (same TMDB number, or same title and year) into one entry with `versions`, 4K first; on Android the Dolby Vision copies come last because their colours are wrong there. Italian copies stay separate. A show fills episodes missing from the chosen copy from the others. Titles hold ids, never URLs; `Xtream.of(settings)` builds the URL when playing.
- Favorites and guide pins are keyed by `Channel.favKey` (name + tvg-id, deliberately not the URL, because URLs contain the IPTV password). `favorites_carry_over.dart` re-matches them by name when a new playlist loads.

**PC ↔ Android sync (`native/syncsvc`, `lib/core/sync_controller.dart`)**
- The Windows app is the source of truth; phones and TVs have zero configuration. `PcSyncServer` serves sealed settings payloads, the finished guide (`/v1/epg`) and the TMDB data (`/v1/genres`). For the last, a device sends the collection (`base`) and version it has and gets only titles looked up since (`native/syncsvc/genres.go`), or everything if its copy is from another collection; its file (`movie_genres.json`) holds both, so this survives restarts.
- Android's `PhoneSyncClient` finds the PC by UDP broadcast on port 47801, then long-polls HTTP on port 47800.
- Crypto: X25519 keys, HKDF, XChaCha20-Poly1305. The PC approves each device once (both screens show a 6-digit code), and the device pins the PC's key on first contact.
- On Android, `managedByPc` is true: settings-changing actions there are no-ops, and the UI hides settings.
- Devices upload a snapshot of their current and previous setup, so the PC can offer "Restore from device".
- `Settings.applySyncPayload` keeps a device's own PIA credentials if the incoming ones are empty. Fingerprints (vpn / playlist / guide) decide whether to reconnect, reload the playlist or reload the guide.

**UI (`lib/ui`)**
- `main.dart` routes the phone and TV to `SyncClientScreen` and Windows to `SetupScreen`.
- `home_screen.dart` holds the three separate sections: Live TV (`ChannelsScreen`), Movies and TV Shows (`VodScreen`). They share one route, so only the `active` one may react to Back. `VodPlayer`/`VodPlayerScreen` play on-demand titles (seekable, returns to its position after a reset) with the mpv properties shared in `baseMpvProps`. Windows ships a newer libmpv than media_kit's (`windows/libmpv.cmake`, pinned by SHA-256) because Dolby Vision profile 5 needs its gpu-next renderer; Android still has media_kit's own, where those titles look green/purple. `TrackChoice` starts a title with its original audio (a track named "original", else TMDB's or the show country's language, else the file's default) and English subtitles only if that audio isn't English; tracks picked by hand count for that movie or show until the app closes. `sid=no` is set before each open because mpv would turn on the file's default track.
- `player_screen.dart` uses media_kit (libmpv). On Android it uses `vo=gpu` / `hwdec=mediacodec` (zero-copy through AImageReader), audio output `audiotrack`, the cache in RAM, and an adjustable audio delay. mpv properties are set in `LivePlayer._configure` (`live_player.dart`). Don't go back to `vo=mediacodec_embed`: Flutter's texture ignores the decoder's crop, so 720p channels on the Google TV Streamer showed a green border. Don't force SurfaceTexture surfaces either: with Dart on the main thread, mpv calls deadlock against frame delivery (ANR).
- **The TV is a first-class target.** Everything must work with a D-pad: focus highlighting is forced on TV (`Device.isTv`), Back at the root calls `Device.moveToBack()` instead of finishing the activity (finishing leaked Flutter engines), the player's key handling deliberately ignores goBack (PopScope owns Back), and the guide grid handles Up/Down itself. `Device` talks to `MainActivity.kt` over the `private_iptv/device` channel.

## Conventions

- `android/` and `windows/` are generated by `setup.ps1` and then patched; `MainActivity.kt` holds hand-written channels (`private_iptv/secure`, `private_iptv/device`). Don't regenerate over them.
- Display times through `hhmm()` in `epg.dart` (12-hour clock).
- Redact credentials in anything shown or logged (`redactUrl` in `epg.dart`).
