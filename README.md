# Private IPTV

An IPTV player for Windows and Android (phones and Android TV) where **every byte of streaming goes through a Private Internet Access WireGuard tunnel. If the tunnel can't be established or drops, nothing plays.**

## How the VPN lock works

The app doesn't depend on the OS VPN or on PIA's desktop/mobile app. It runs its own WireGuard client inside the app process (wireguard-go plus the gVisor userspace TCP/IP stack, in `native/vpn`). That tunnel has its own network stack, so a connection dialed through it can only leave the device as encrypted WireGuard packets to PIA. You don't need admin rights, a Windows driver, or Android's VpnService, and other apps on the device are unaffected.

```
 mpv/ffmpeg ──► 127.0.0.1 gateway ──► WireGuard netstack ──UDP──► PIA server ──► IPTV provider
 (player)        (Go, token-auth)      (in-process)
```

There are five layers of enforcement:

1. **The gateway only dials through the tunnel.** `native/vpn/gateway.go` has no code path that opens a socket on the host network. The upstream HTTP client's only dialer is `tunnel.dial`, and system proxies are disabled.
2. **Kill switch.** While the tunnel isn't verified healthy, the gateway answers every request with 503. When the tunnel drops, all in-flight streams are cut at once, because their contexts are tied to the tunnel's context. The player screen also stops mpv.
3. **The player only gets loopback URLs.** HLS playlists are rewritten so that every segment, key, map and rendition URI also points at the gateway.
4. **mpv's `http-proxy` is the gateway** (with Basic auth). Any URL the player opens that wasn't rewritten, such as an absolute DASH `BaseURL` or an HTTPS `CONNECT`, still goes through the tunnel.
5. **FFmpeg protocol whitelist** is `http,https,tcp,tls,crypto,httpproxy,data`. UDP, RTP, RTMP and RTSP can't be opened at all. Channels that use those schemes show as unsupported, because they can't be routed through the gateway.

**One exception:** the Sports page gets its game list and scores from ESPN's public scoreboard over the normal internet connection, because ESPN refuses VPN servers. ESPN sees your real IP address, a league and a date, nothing about your provider or channels. `lib/core/espn.dart` refuses any other address. Team logos and the games' streams still go through the tunnel.

**How a connection is verified:**
- The app logs in to PIA, then registers a fresh WireGuard key with the server's API on port 1337. That TLS connection is pinned to PIA's CA in `native/vpn/ca.rsa.4096.crt`, taken from [pia-foss/manual-connections](https://github.com/pia-foss/manual-connections), and the server's CN is checked.
- The tunnel counts as up only after a DNS lookup through PIA's in-tunnel DNS server succeeds (that server is reachable only through the tunnel) and a WireGuard handshake has completed.

**How health is monitored:**
- The monitor checks every 2 s.
- The tunnel is marked dead if its handshake is older than 180 s, or if two DNS probes through the tunnel fail after 20 s with no bytes received.
- After that, the app reconnects automatically with backoff. Playback stays blocked until the tunnel is verified again.

**What still uses the normal network:** only PIA's own control plane, which has to work before a tunnel exists:
- login (`privateinternetaccess.com`)
- the server list (`serverlist.piaservers.net`)
- `addKey`
- the latency probe for "Auto"

The M3U playlist, channel logos, guide (XMLTV) downloads and every stream all go through the tunnel.

## Features

- **Playlist sources:** an M3U link, or a provider login (server, username, password) using the Xtream Codes API (`player_api.php`). `get.php` links are detected and loaded through the API, because many providers block the plain M3U download (HTTP 884). Links with `user:pass@` also work.
- **Channel groups:** only US, UK, Canadian and Italian groups are shown, plus Christmas (by the code the group's name starts with). Starred channels from other groups stay in your favorites.
- **TV guide:** XMLTV from the playlist/provider plus any number of extra guide URLs. Channels are matched by `tvg-id`, then by name, then by US call sign. The guide grid and the player's info panel show what's on now and next.
- **Favorites:** star channels in the list or the player. For favorites without guide data, the app can search free public guides (i.mjh.nz, epgshare01) or let you pin a guide channel by hand. Favorites and pins carry over to a new playlist that has the same channel names.
- **PC ↔ Android sync:** the Windows app is the master copy. Phones and TVs on the same Wi-Fi find it on their own (UDP 47801, HTTP 47800) and mirror its VPN, playlist, guide and favorites; the PC also sends its finished guide. Each device is approved once on the PC after both screens show the same 6-digit code, and traffic is end-to-end encrypted (X25519 + XChaCha20-Poly1305). Devices keep a backup of their last setup, which the PC can restore from (Settings → Android sync → Restore from device). Windows Firewall must allow the app on your network profile (Private for home Wi-Fi).
- **Android TV:** works fully with the remote. Video is hardware-decoded straight to the screen.

## Performance

- **Playback:** libmpv (via media_kit) with hardware decoding and a 20-second in-memory cache (64 MB demuxer buffer on Windows, 32 MB on Android). On Android, MediaCodec decodes in hardware and mpv draws the frames on the GPU without copying them (`hwdec=mediacodec`, `vo=gpu`). AudioTrack provides accurate A/V timing. The player's info bar shows buffer length, download speed and stalls.
- **Guide:** XMLTV is parsed in Go as a stream, so large guides (60 MB+) don't need much memory, and only channels in the playlist are kept.
- **Gateway:** it's written in Go and streams with pooled 128 KB buffers. HTTP/2 and keep-alive connections over the tunnel are reused across HLS segments.
- **Large channel lists:** the M3U parser runs on a background isolate, and 100k+ channel lists are fine. The channel list uses fixed-height rows (`itemExtent`), so scrolling costs the same however long the list is. Logos are decoded at display size.
- **UI polling:** the VPN status check is a cheap synchronous FFI call made once per second. Blocking calls run off the UI isolate.

## Building

Requirements:
- Flutter (stable)
- Go 1.22 or later
- **Windows:** Visual Studio 2022 (or Build Tools) with "Desktop development with C++", plus mingw-w64 `gcc` on PATH (cgo needs it to build `piacore.dll`). Flutter's Windows build also needs to create symlinks, so turn on **Developer Mode** or run `flutter build windows` from an **administrator** terminal. The output is a plain portable folder: `build\windows\x64\runner\Release\private_iptv.exe` plus its DLLs. There's no installer and no Store package.
- **Android:** the Android SDK and NDK

```powershell
.\tool\setup.ps1
```

`setup.ps1` does four things:
- generates the `windows/` and `android/` folders
- patches them: adds the INTERNET permission and Android TV launcher to the Android manifest, and bundles `piacore.dll` into the Windows build
- builds the Go core for Windows and for Android arm64, armv7 and x86_64
- runs `flutter pub get`

After that:

```powershell
flutter run -d windows
```

```powershell
flutter build apk --release --split-per-abi
```

To rebuild only the native core, run `.\tool\build_native.ps1`. It takes `-WindowsOnly` or `-AndroidOnly` if you want just one platform.

### Testing the VPN core without Flutter

`piacli` is pure Go and doesn't need cgo:

```powershell
cd native; go test ./...; go run ./cmd/piacli -regions
```

```powershell
$env:PIA_USER="p1234567"; $env:PIA_PASS="..."; go run ./cmd/piacli -region auto -url "http://provider/stream.m3u8"
```

It prints a `127.0.0.1` URL. You can open it in `mpv` to confirm playback through the tunnel. Disconnect your network adapter and the stream dies.

## Releases and auto-update

`.github/workflows/release.yml` builds the Windows app and the arm64 and armeabi-v7a APKs, then publishes them as a GitHub release along with `latest.json` and `SHA256SUMS.txt`. To start a release:

```powershell
.\tool\release.ps1 1.2.0
```

That sets the version in `pubspec.yaml`, commits it, tags `v1.2.0` and pushes. You can also use **Run workflow** on the Actions tab and type a version there.

**One-time setup:** phones and TVs accept an update only when it's signed with the same key as the installed app. Local builds use `%USERPROFILE%\.android\debug.keystore`, so give the workflow that key as a secret:

```powershell
gh secret set ANDROID_KEYSTORE_B64 --body ([Convert]::ToBase64String([IO.File]::ReadAllBytes("$env:USERPROFILE\.android\debug.keystore")))
```

**How the apps update (`lib/core/updater.dart`):** release builds know their version (`--dart-define=APP_VERSION`). Once the VPN is up, and every 6 hours after that, they fetch `releases/latest/download/latest.json` from GitHub. The request goes **through the tunnel gateway** like every other fetch. If a newer version is out, they download it the same way and check its size.

- **PC:** the update installs on its own while the window is in the tray. A detached PowerShell script waits for the app to exit, unpacks the zip over the app folder and starts the app again. Settings in `%APPDATA%` aren't touched. If the window is open, a banner offers **Restart and update**. Settings → Software update has **Check now**. The script logs to `%TEMP%\PrivateIPTV-update\install.log`.
- **Phone and TV:** a banner offers **Install**, and an update downloaded earlier installs when the app next starts. The first in-app update shows Android's "Update this app?" prompt, and on Android 12+ later ones can install silently. After a silent update, start the app again.
- **Local builds** (no `APP_VERSION`) never update themselves. They show the latest release in Settings, and you can install it from there by hand.

## Usage

1. **On the PC:** enter your PIA username (`p1234567`) and password, and pick a region or "Auto (fastest)". Then either paste an M3U link or choose **Provider login** and enter the server, username and password. You can change the playlist and guide URLs later in Settings without disconnecting.
2. **On a phone or TV:** install the APK and open it on the same Wi-Fi. Check that the code it shows matches the one on the PC, then click **Allow** on the PC. There's nothing to set up on the device.
3. Settings are encrypted at rest. On Windows they use DPAPI and are stored in `%APPDATA%\PrivateIPTV\settings.bin` (with a `.bak` copy), readable only by your Windows account. On Android they use AES-GCM with an Android Keystore key that can't be extracted (see `lib/core/secure_blob.dart` and `MainActivity.kt`). The PIA password is saved only if "Remember" is on.
4. Player controls (keyboard or remote):
   - Up/Down or Page Up/Down: change channel
   - OK/Enter: show the info bar, then play or pause
   - Left/Right: adjust lip sync in 50 ms steps
   - F or the yellow button: favorite
   - Esc/Back: hide the info bar, then go back
5. **Guide on a TV remote:** Up/Down moves between channels at the same time of day. OK on a show that's on now starts the channel; on any other show it opens the details. A long press always opens the details.
6. **Movies and TV Shows:** a title you stopped comes back under **Continue watching**, and starred ones under **Favorites** (in the category list; on a phone, buttons above the posters). A show's page starts on the episode that is next, and after an episode the next one plays by itself: OK or a click on the offer skips the credits, Back turns it down. The check mark beside an episode marks it as watched. Each profile has its own, shared between the PC, phone and TV through the PC.

## Limitations

- **IPv4 only inside the tunnel.** IPv6-only stream hosts won't play, and they won't leak either.
- **Sync needs the PC app running** on the same network. If the PC can't be reached, a device keeps using its last settings and downloads the guide itself.
- **Movies and TV Shows need a provider login** (or a `get.php` link) and an admin profile. They show English, Italian and Japanese anime by genre ("Show all languages" in the category list brings back the rest). Copies of a title are one entry that plays in 4K if there is one (on phones and TVs, Dolby Vision copies come last because their colours are wrong there); the title's page lets you pick another copy. Each device saves both lists, so they show right away the next time, and updates them in the background; only the first time, after changing the provider or after "Show all languages" you wait for the download. Categories sort by release date, highest rated or A–Z; Recently added and search results keep their own order. Movie genres and exact release dates and ratings come from themoviedb.org: paste a free API key in the PC's Settings and it looks them up through the VPN. Every night at 1:30 AM (or as soon as possible after a missed night) the PC app, if it's running, looks for new titles; titles from the last six months are refreshed every two weeks, others every five months. Phones and TVs keep their own copy, get only the changes from the PC, and never contact TMDB's API. Without a key, movies are sorted by the provider's categories. Catch-up isn't loaded. "Check for movies and shows" (PC: Settings; phone: ⋮ → Movies and shows; TV: the sync button) only counts what the provider offers.
- **A show that has no more episodes leaves Continue watching** and doesn't return by itself when a new one comes out. The show's page does start on the new one.
- **Multicast UDP/RTP channels can't be played,** by design.
