# LanBeam `v1.0.0`

**100% offline local-network bridge** connecting a **Windows PC Hub** (`windows-pc/` — Rust + Tauri v2) and an **Android Companion** (`lib/` + `android/` — Flutter / Dart) over the shared **`lanbeam/1`** wire protocol. No internet, no cloud relay, no user accounts, and no USB cables required.

---

## Features (`v1.0.0` — Phases 1–12)

| Phase | Capabilities |
| :- | :--- |
| **1** | **Multi-PC Discovery & Pairing** — UDP `:45820` LAN/Hotspot discovery, QR + 6-digit PIN HMAC pairing, pinned TLS 1.3 `:45821`, concurrent multi-PC switcher, single-instance guard, tray minimize & graceful quit. |
| **2** | **Clipboard & URL Beam** — Two-way text clipboard sync (SHA-256 echo-loop guard), quick `http`/`https` link launch, Android Share Sheet integration. |
| **3** | **Streaming File / Photo / APK Drop** — Zero-RAM-bloat chunked HTTPS streaming (`.lanbeam.part` atomic writes), multi-PC fan-out, cancel & cleanup. |
| **4** | **Universal Media & Power Remote** — 3-tier Win32 media engine (PotPlayer, VLC, MPC-HC/BE, MPV, browsers), Core Audio volume/mute, synced Sleep/Shutdown countdown. |
| **5** | **Couch Trackpad, Air-Scroll & Keyboard** — Authenticated low-latency `UDP :45822` relative pointer/scroll, Unicode typing, and 1-tap movie hotkeys. |
| **6** | **Wake-on-LAN, Audio Switcher & HUD** — UDP `:9` Magic Packet wake, Core Audio output switching, PC CPU/RAM/disk telemetry, phone battery alerts. |
| **7** | **Smart Continuity** — Call auto-pause (optional resume), mirrored notifications with 1-click 2FA/OTP copy, and loud Find My Phone locator ring. |
| **8** | **PC ↔ PC Mesh & Auto-Backup Rules** — Direct Rust PC-to-PC TLS 1.3 mesh, watched Beam Folder sync, and incremental SHA-256 `DCIM/Screenshots` backups. |
| **9** | **Zero-Copy File Browser & `HTTP 206`** — Browse pinned PC folders and scrub full-quality media directly via authenticated RFC 9110 Range requests and a localhost-only proxy. |
| **10** | **Screen Peek, Screenshot Grab & LAN Mic/Cam** — Multi-monitor Win32 GDI PNG screenshots & live multipart Peek, authenticated binary `UDP :45823` / HTTPS LAN Mic (monitor OFF by default), and Camera2 JPEG LAN Cam with localhost-only OBS/VLC MJPEG output. |
| **11** | **Private Listening, Image Clipboard, Resumable Folders & Macro Deck** — `LBA1` WASAPI loopback PC Audio → Phone (`GET /api/v1/audio/listen`), memory-only lossless PNG image clipboard sync (`CF_DIB`/`PNG` + Android `FileProvider`), preserved `relativePath` whole-folder drops with `?offset=` / HTTP `Range` `206` resume, and PC-owned DPAPI Custom Macro Deck tiles synced read-only to Android. |
| **12** | **Always-On Background Bridge, Lock-Screen Remote, Quick Settings Tiles, Tactile Wake Screen & Windows Auto-Start** — Persistent Android `connectedDevice\|mediaPlayback` foreground service (`LanBeamBridgeService`) keeping TLS WSS, Private Listening, Call Auto-Pause, 2FA/OTP mirroring, and Find My Phone alive when locked; framework `MediaSession` lock-screen controls & hardware Volume Rocker → PC Volume (`±5%`); 4 Quick Settings tiles (`PC Play/Pause`, `Private Listen`, `Beam Clipboard`, `Wake PC / Screen`); tactile vibrating **`Wake PC Screen`** button (`SC_MONITORPOWER -1` + zero-net mouse jiggle); and Windows Registry Run auto-start minimized to tray (`--minimized`). |

---

## Security Highlights

- **Mandatory TLS 1.3 & Cert Pinning** on all control, transfer, streaming, and capture traffic (no plaintext data ports).
- **Constant-Time Auth (`subtle::ConstantTimeEq`)** on bearer tokens, pairing HMAC-SHA256 proofs, `UDP :45822` input MACs, `UDP :45823` `LBM1` mic packets, and localhost MJPEG path tokens.
- **Brute-Force & Replay Defense**: 120s pairing TTL with 5-attempt `423` lockout; strict monotonic `seq` anti-replay on UDP input & mic channels.
- **Encrypted Credential Storage**: Windows DPAPI vault (`%LOCALAPPDATA%\LanBeam\vault.dpapi`) and Android Keystore (`flutter_secure_storage`, with `android:allowBackup="false"`) with redacted `Debug` / `toString` logs.
- **Strict Input & Path Hygiene**: canonical root containment, symlink/traversal/reserved-name blocking, `http`/`https`-only URL validator, JPEG SOI checks, size caps, privacy toggles (`403` when disabled), and zero `innerHTML` in WebView2 UI.

---

## Development, Testing & Release Builds

### Windows PC Hub (`windows-pc/` — Rust + Tauri v2)

```powershell
# 1. Typecheck and build the WebView2 UI bundle
cd windows-pc
npm run typecheck; npm run build

# 2. Lint and test the Rust hub (offline)
cd src-tauri
cargo fmt --check
cargo clippy --all-targets --offline -- -D warnings
cargo test --offline

# 3. Build Windows release installers (NSIS setup .exe + MSI)
cd ..
npx tauri build
```

Output installers: `windows-pc/src-tauri/target/release/bundle/nsis/` and `windows-pc/src-tauri/target/release/bundle/msi/`.

> **Note:** Windows installers are currently unsigned, so Windows SmartScreen may show an "Unknown publisher" prompt on first launch. Verify downloads against the release `SHA256SUMS.txt`.

### Android Companion (`lib/` + `android/` — Flutter)

Release builds require a signing keystore configured in `android/key.properties` (gitignored) or via `LANBEAM_KEYSTORE_PATH`, `LANBEAM_STORE_PASSWORD`, `LANBEAM_KEY_ALIAS`, and `LANBEAM_KEY_PASSWORD` environment variables.

```powershell
# 1. Restore dependencies, analyze, and run tests
flutter pub get
flutter analyze
flutter test

# 2. Build signed Android release APKs
flutter build apk --release --split-per-abi
flutter build apk --release
```

Output APKs: `build/app/outputs/flutter-apk/`

---

## Architecture & Roadmap

See [PLAN.md](PLAN.md) for the full `lanbeam/1` wire protocol specification, security threat model, monorepo layout, and Stitch v5 screen blueprint directory.

---

## License

Licensed under the [MIT License](LICENSE).
