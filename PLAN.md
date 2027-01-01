# LanBeam — Zero-Internet Multi-PC (Rust + Tauri v2) ↔ Android (Flutter) Bridge (Engineering Plan)

> [!IMPORTANT]
> **Status:** **Phases 1–12 implemented and verified for `v1.0.0`.** Version labels such as `v1.0`–`v2.2` in the engineering roadmap sections below were internal development milestones consolidated into the initial **`v1.0.0`** release.
> - **Windows PC Hub (`windows-pc/`):** Native **Rust + Tauri v2** desktop application (`tokio` + `axum` + `rustls` backend + lightweight TypeScript/HTML/CSS WebView2 frontend).
> - **Android Companion (`lib/` + `android/`):** **Flutter / Dart** app interoperating 1:1 with the Rust PC server over the language-agnostic **`lanbeam/1`** wire protocol.
> - **Verification:** Cross-language golden vectors (`protocol/golden_vectors_v1.json`), Rust offline `fmt`/`clippy`/`test`, Flutter `analyze`/`test`, and `flutter-reviewer` audits all passing across Phases 1–12.

---

## 1. Product Vision & Confirmed Architectural Decisions

- **Project Name:** **LanBeam** (`lan_beam`)
- **Workspace Path:** `D:\programming\projects\lan_beam`
- **GitHub Repository:** https://github.com/blackjoker94/lan_beam (`PUBLIC`)
- **Core Goal:** A fast, lightweight, **100% offline local-network bridge** (Wi-Fi, Ethernet, or Mobile Hotspot) connecting an **Android phone** to **multiple Windows PCs** simultaneously—no internet, no cloud relay, no user accounts, and no USB cables required.

### Confirmed Decisions

| # | Decision Area | Locked Choice | Rationale |
| :- | :--- | :--- | :--- |
| 1 | **App & Repo Name** | Keep **LanBeam** (`lan_beam`) | Short, memorable, already initialized and public on GitHub. |
| 2 | **Project Structure & Stack** | **Monorepo: Rust + Tauri v2 Windows Hub (`windows-pc/`) + Flutter Android Companion (`lib/` + `android/`)** | Rust + Tauri v2 eliminates Flutter Windows desktop runner overhead, achieves tiny idle RAM/CPU footprint while minimized to tray, gives direct type-safe access to Win32 / Core Audio / DPAPI via Microsoft's official `windows` crate, delivers high-throughput `tokio` + `axum` + `rustls` networking, and renders the Stitch v5 frosted optical-glass UI natively with CSS `backdrop-filter`—while Android keeps Flutter's mobile UI, Camera QR scanner, Share Sheet, and Keystore ergonomics. |
| 3 | **Multi-PC Connectivity** | **Core v1 from Phase 1** (`Map<String, PeerSessionEntry>` on Android) | Phone pairs with unlimited Rust Windows PCs and maintains concurrent pinned-TLS `WSS` connections with isolated per-PC credentials, a 1-tap **Active Target PC Switcher**, and **Send to All Online PCs** broadcast actions. |
| 4 | **Windows System Tray** | Tauri v2 native `tray-icon` (`TrayIconBuilder`); hide/destroy WebView on Close (`X`) + explicit **`Quit LanBeam`** | Keeps the background Tokio HTTPS/WSS/UDP bridge alive at near-zero memory while watching movies. Right-clicking the tray icon (and the in-app footer) exposes **`Quit LanBeam`**, which triggers graceful shutdown, closes sockets, removes the tray icon, and exits. |
| 5 | **Android Share Sheet** | Register `"LanBeam — Send to PC"` (Phases 2 & 3) | Lets users tap Android's built-in **Share** button inside YouTube, Brave, Chrome, or Gallery to beam a link, text, or file straight to a PC without opening LanBeam first. |
| 6 | **Android Incoming Files** | Auto-save to `Download/LanBeam/` (Phase 3) | Zero-friction default with instant **Open / Install APK** quick actions, plus an optional custom folder selector in Settings. |
| 7 | **PC Media Player Engine (Rust Win32)** | **3-Tier Universal Player Support** (Phase 4) via official `windows` crate | Works across **PotPlayer, VLC, MPC-HC/MPC-BE, MPV, KMPlayer, GOM, WMP, Spotify, and Brave/Chrome/Edge (YouTube/Netflix/Twitch)** via global media keys + smart window seek targeting + Windows Core Audio master volume. |

---

## 2. Clean Architecture, State Management & Monorepo Folder Blueprint

LanBeam enforces strict unidirectional layering on **both** platforms, connected solely over the language-agnostic **`lanbeam/1`** wire protocol:

- **Windows PC (`windows-pc/` — Rust + Tauri v2):** `ui (Presentation)` → `commands (Thin IPC Adapters)` → `domain (Pure Rust Traits & Redacted Entities)` → `core / infrastructure (Tokio Network, Rustls/HMAC Security, DPAPI Store, Win32 Platform Adapters)`.
- **Android (`lib/` — Flutter / Dart):** `presentation (Widgets + Cubits)` → `domain (Pure Dart Entities & Repo Contracts)` → `data (Repo Impls, Manual DTOs, Keystore)` → `core (Dart lanbeam/1 Client Codecs, UDP Discovery, Pinned-TLS WSS Pool, Android Share/Camera Adapters)`.

```mermaid
flowchart TB
  subgraph WIN["Windows PC Hub (windows-pc/ · Rust + Tauri v2)"]
    WinUI["Windows Hub Web UI (Tauri v2 · 1440x900)"]
    Cmds["Thin Tauri Commands (IPC Adapters)"]
    RDom["Domain Layer (Pure Rust Traits & Redacted Entities)"]
    RNet["Core Network (Tokio · Axum · Rustls · UDP :45820/:45822)"]
    RSec["Core Security (rcgen · HMAC · subtle · DPAPI)"]
    RPlat["Win32 Platform (windows crate · Tray · Media · Audio · Power)"]
  end

  subgraph WIRE["lanbeam/1 Local Network Boundary (100% Offline LAN)"]
    LanProto["UDP :45820 Discovery · TLS 1.3 HTTPS/WSS :45821 · UDP :45822 Input"]
  end

  subgraph AND["Android Companion (lib/ · Flutter / Dart)"]
    MobUI["Android Companion UI (390x844)"]
    Cubits["Feature Cubits (Dart 3 sealed states)"]
    DDom["Domain Layer (Pure Dart · Zero Flutter Imports)"]
    DData["Data Layer (Repo Impls · Manual DTOs · Keystore)"]
    DCore["Core Engine (RawDatagramSocket · Pinned WSS Pool · Share/Camera)"]
  end

  WinUI --> Cmds
  Cmds --> RDom
  RDom --> RNet
  RDom --> RSec
  RDom --> RPlat
  RNet --> RSec

  RNet <--> LanProto
  LanProto <--> DCore

  MobUI --> Cubits
  Cubits --> DDom
  DData ..-> DDom
  DData --> DCore
```

### Monorepo Folder Blueprint

```text
lan_beam/
├── PLAN.md
├── README.md
├── pubspec.yaml                             # Android Companion Flutter dependencies
├── assets/
│   └── icons/
│       └── app_icon.ico                     # Shared app & Windows tray icon
├── windows-pc/                              # NEW: Native Rust + Tauri v2 Windows PC Hub
│   ├── package.json                         # Minimal Vite + TypeScript + @tauri-apps/api
│   ├── vite.config.ts
│   ├── tsconfig.json
│   ├── ui/                                  # Lightweight WebView2 UI (Stitch v5 Optical Glass)
│   │   ├── index.html
│   │   └── src/
│   │       ├── main.ts
│   │       ├── styles/
│   │       │   └── tokens.css               # Dark studio tokens, glass rims, LED accents
│   │       ├── ipc/
│   │       │   └── tauri_bridge.ts          # Typed invoke() & listen() wrappers (zero logic)
│   │       └── views/
│   │           ├── pairing/                 # Centered Hub Orb, QR panel, PIN countdown
│   │           ├── clipboard/               # Clipboard Beam & Quick URL Links
│   │           ├── transfer/                # Drag-and-drop File Drop & Transfer Pipeline
│   │           ├── remote/                  # Media state & Sleep/Shutdown countdown
│   │           ├── hud/                     # System HUD, Audio Switcher, WoL & OTP
│   │           └── mesh/                    # v1.4–v2.0 PC↔PC Mesh & Console
│   └── src-tauri/
│       ├── Cargo.toml
│       ├── tauri.conf.json
│       ├── build.rs
│       ├── capabilities/
│       │   └── default.json                 # Least-privilege Tauri v2 ACL capabilities
│       ├── icons/
│       │   └── app_icon.ico
│       ├── src/
│       │   ├── main.rs                      # Entry point (delegates to lib.rs)
│       │   ├── lib.rs                       # App builder, tray setup, background task lifecycle
│       │   ├── state.rs                     # Arc<AppState> + CancellationToken
│       │   ├── commands/
│       │   │   ├── pairing_cmd.rs
│       │   │   ├── clipboard_cmd.rs
│       │   │   ├── transfer_cmd.rs
│       │   │   ├── remote_cmd.rs
│       │   │   └── hud_cmd.rs
│       │   ├── domain/
│       │   │   ├── entities.rs              # Pure Rust structs (redacted fmt::Debug)
│       │   │   └── services.rs              # Pure domain traits & rules
│       │   └── core/
│       │       ├── error.rs                 # thiserror AppError + AppResult<T> for IPC
│       │       ├── protocol/
│       │       │   ├── constants.rs         # Mirrors Dart ProtocolConstants byte-for-byte
│       │       │   ├── discovery_packet.rs
│       │       │   ├── pairing_qr.rs
│       │       │   ├── wire_envelope.rs
│       │       │   └── udp_input.rs
│       │       ├── security/
│       │       │   ├── cert_service.rs      # rcgen X.509 cert + SHA-256 certFp
│       │       │   ├── hmac_verifier.rs     # ring/hmac + subtle::ConstantTimeEq + CSPRNG
│       │       │   ├── credential_store.rs  # Windows Credential Manager / DPAPI store
│       │       │   ├── url_validator.rs     # Strict http/https whitelist via url crate
│       │       │   ├── path_sanitizer.rs    # Traversal + NTFS reserved name defense
│       │       │   └── otp_extractor.rs     # Phase 7: 2FA/OTP code extraction
│       │       ├── network/
│       │       │   ├── nic_enumerator.rs    # Active IPv4 adapters & subnet broadcasts
│       │       │   ├── udp_discovery.rs     # UDP :45820 broadcast/multicast responder
│       │       │   ├── https_wss_server.rs  # Axum + Rustls TLS 1.3 + WSS hub (:45821)
│       │       │   ├── file_stream_routes.rs# Zero-RAM-bloat streaming upload/download
│       │       │   ├── udp_input_listener.rs# Phase 5: HMAC-authenticated UDP :45822
│       │       │   └── wol.rs               # Phase 6: Wake-on-LAN Magic Packet sender
│       │       └── platform/
│       │           ├── tray_window.rs       # TrayIconBuilder, minimize-to-tray, Quit
│       │           ├── clipboard_win.rs     # Windows clipboard read/write + SHA-256 guard
│       │           ├── media_control_win.rs # 3-tier Win32 SendInput + EnumWindows router
│       │           ├── power_control_win.rs # SetSuspendState / shutdown.exe + timer
│       │           ├── input_send_win.rs    # Phase 5: relative mouse, scroll, Unicode keys
│       │           ├── audio_endpoints_win.rs# Phase 6: IAudioEndpointVolume / PolicyConfig
│       │           └── telemetry_win.rs     # Phase 6: CPU/RAM/disk telemetry snapshot
│       └── tests/
│           ├── hmac_verifier_test.rs
│           ├── tls_pinning_test.rs
│           ├── protocol_golden_test.rs      # Shared JSON vectors verified against Dart
│           ├── pairing_lockout_integration_test.rs
│           ├── path_sanitizer_test.rs
│           └── streaming_transfer_test.rs
├── lib/                                     # Android Companion Flutter app (lanbeam/1 client)
│   ├── main.dart
│   ├── app.dart
│   ├── core/                                # Shared Dart protocol, security, network, theme
│   └── features/                            # pairing, clipboard, transfer, remote, input, hud, continuity
├── android/                                 # Android native project (Keystore, Camera, Share Sheet)
├── test/                                    # Mirrors lib/ (zero-codegen Dart unit + TLS tests)
└── windows/                                 # Legacy Flutter Windows runner (deprecated once windows-pc/ ships)
```

### Mandatory Engineering Rules

- **Rust / Tauri v2 Rules (Windows PC Hub — `windows-pc/`):**
  - Zero business logic in `ui/` TypeScript—only DOM rendering, interaction, and typed `invoke()` / `listen()` calls to Rust.
  - Thin `#[tauri::command]` handlers that delegate straight into `domain` / `core`.
  - Zero `.unwrap()` or `.expect()` in non-test code; all errors flow cleanly through `thiserror` `AppError` / `AppResult<T>`.
  - `tokio_util::sync::CancellationToken` coordinates graceful shutdown of the HTTPS/WSS server, UDP discovery, UDP input listener, and power timer on **`Quit LanBeam`**.
  - Custom `fmt::Debug` implementations redact `auth_token`, `pin`, and private key material.
  - `subtle::ConstantTimeEq` is mandatory for all bearer token, HMAC pairing proof, and UDP input MAC comparisons.
  - Quality gates: `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, and `cargo test`.
- **Flutter / Dart Rules (Android Companion — `lib/`):**
  - `flutter_bloc` (`Cubit`) + Dart 3 `sealed class` states with value equality. **Zero Freezed, zero `json_serializable`, zero `mockito`, zero `build_runner`.**
  - Zero `package:flutter/...` imports anywhere under `domain/`. No `domain/use_case/` layer—Cubits talk directly to repository contracts (`domain/repo/`).
  - `get_it` service locator: screen/route Cubits registered with `registerFactory` (never `registerLazySingleton`). Every post-`await` `emit(...)` guarded with `if (isClosed) return;`.
  - Quality gates: `flutter analyze` (`No issues found!`), `flutter test` (`All tests passed!`), and isolated read-only `flutter-reviewer` audit.
- **UI & Cross-Language Protocol Gates:**
  1. **Stitch-First UI Gate:** Every new screen (`1440×900` Tauri Web UI and `390×844` Android Flutter UI) is designed, rendered via screenshot, and audited by Stitch critique **before** writing UI code.
  2. **Cross-Language Golden Protocol Gate:** Shared JSON golden test vectors verify byte-identical `lanbeam/1` serialization/deserialization between Rust (`serde_json`) and Dart (`dart:convert`).

---

## 3. Wire Protocol Specification (`lanbeam/1`)

All ports, JSON keys, cryptographic proofs, and routes remain **100% identical** between the Rust Windows Hub and the Flutter Android Companion.

### 3.1 Zero-Config LAN & Mobile-Hotspot Discovery (`UDP :45820`)

OS mDNS (Bonjour/Avahi) frequently fails on Windows desktops without Bonjour installed and across Android/Windows **Mobile Hotspot** virtual subnets (`192.168.137.x` / `192.168.43.x`). LanBeam uses direct UDP sockets—`network-interface` + `socket2` + `tokio::net::UdpSocket` on Windows (Rust), and `RawDatagramSocket` on Android (Dart):

- Enumerates all active IPv4 adapters and sends probes to:
  1. Each interface's directed `/24` broadcast address (e.g., `192.168.1.255`, `192.168.137.255`).
  2. Global broadcast `255.255.255.255:45820`.
  3. Multicast group `239.255.76.66:45820` (joined defensively per interface).
  4. Hotspot DHCP gateway candidate `.1` (for phone-hosted hotspots where broadcast is filtered).
- **Manual `IP:Port` Fallback:** Always available for networks with strict AP client isolation.
- **Discovery Packet Limits:** Compact UTF-8 JSON (`<= 1024 bytes`), `DISCOVER_REQ` / `DISCOVER_RES`, `3s` broadcast interval. Peers unseen for `> 15s` are pruned from the live list.

```json
{
  "proto": "lanbeam/1",
  "type": "DISCOVER_RES",
  "deviceId": "8f1c9a2e-...",
  "deviceName": "Gaming-PC",
  "platform": "windows",
  "httpsPort": 45821,
  "certFp": "<64-char-lowercase-sha256-of-der-cert>",
  "capabilities": [
    "pairing.v1",
    "clipboard.v1",
    "url.v1",
    "transfer.v1",
    "remote.media.v1",
    "remote.power.v1"
  ],
  "macAddress": "A4:BB:6D:11:22:33",
  "ts": 1767012000000
}
```

> [!TIP]
> Capturing `capabilities` and optional `macAddress` in Phase 1 means **Wake-on-LAN (Phase 6)** and feature gating across mixed app versions work seamlessly without forcing users to re-pair devices.

### 3.2 Self-Signed TLS 1.3, QR + 6-Digit PIN HMAC Pairing & Cert Pinning (`HTTPS :45821`)

All control, clipboard, URL, file, and remote traffic travels exclusively over **TLS 1.3** (`axum` + `axum-server` + `rustls` on the Rust Windows PC; pinned `HttpClient` / `WebSocket` on Flutter Android)—never plaintext HTTP or WS.

- The Rust Windows Hub generates a persistent self-signed X.509 certificate (`rcgen`) and computes its 64-character lowercase hex SHA-256 DER fingerprint (`certFp`).
- Android verifies the server's exact DER SHA-256 fingerprint during TLS handshake (`badCertificateCallback` / pinned `SecurityContext`) before sending any secret or token.

```mermaid
sequenceDiagram
  participant PC as "Windows PC (Rust Axum/Rustls :45821)"
  participant PH as "Android Phone (Flutter Client)"

  Note over PC: "Opens ephemeral pairing session (TTL 120s, max 5 tries)"
  Note over PC: "Shows QR URI (all IPv4s, certFp, nonce, 6-digit PIN)"
  PH->>PC: "Race all IPs: GET /api/v1/info (verify TLS DER SHA-256 == certFp)"
  PC-->>PH: "200 OK (deviceId, name, certFp, pairingOpen, pairingNonce, capabilities)"
  Note over PH: "Compute hmacProof = HMAC-SHA256(pin:nonce, clientCertFp|serverCertFp|clientId)"
  PH->>PC: "POST /api/v1/pair/complete (pinned TLS + hmacProof + client identity)"
  Note over PC: "Verify TTL, attempts < 5, subtle constant-time HMAC check"
  Note over PC: "Issue 256-bit authToken, save in DPAPI/CredMgr, close pairing session"
  PC-->>PH: "200 OK (serverDeviceId, serverName, serverCertFp, authToken)"
  Note over PH: "Save PC record in Android Keystore (isolated per PC)"
  PH->>PC: "Upgrade WSS /api/v1/ws (pinned TLS + x-device-id + Bearer authToken)"
  PC-->>PH: "101 Switching Protocols + session.ack"
```

- **QR Code URI Format (Multi-IP Parallel Race):**
  ```text
  lanbeam://pair?v=1&id=<pcId>&name=<urlEncodedName>&ips=192.168.1.15,192.168.137.1&port=45821&fp=<sha256Hex>&nonce=<base64Url>&pin=<6digits>
  ```
  Android parses all listed IPv4 addresses and races `GET /api/v1/info` connections in parallel (`Future.any`) so multi-NIC Windows PCs connect instantaneously over whichever LAN/Hotspot adapter is reachable.
- **Manual IP + 6-Digit PIN Flow:**
  1. User enters PC `IP`, `Port` (default `45821`), and the `6-digit PIN` shown on the PC.
  2. Phone calls `GET https://<ip>:<port>/api/v1/info`, verifies the server's TLS certificate SHA-256 matches `certFp`, reads the active public `pairingNonce`, computes `hmacProof`, and submits `POST /api/v1/pair/complete` pinned to that exact certificate.
- **HMAC Proof Formula (Exact Cross-Language Match):**
  - `key = UTF-8("{pin}:{nonce}")`
  - `message = UTF-8("{clientCertFp.toLowerCase()}|{serverCertFp.toLowerCase()}|{clientDeviceId}")`
  - `proof = lowercase_hex(HMAC-SHA256(key, message))`
- **Brute-Force Protection:** Every pairing session expires after **`120s`**, returns `403` with `remainingAttempts` on wrong PIN, and locks/invalidates (`423`) immediately after **`5` failed HMAC attempts**.
- **Protected HTTP Routes & Post-Pairing Middleware:**
  - Public: `GET /api/v1/info`, `POST /api/v1/pair/complete` (gated by active pairing session).
  - Protected: `GET /api/v1/ping`, `POST /api/v1/unpair`, `GET /api/v1/ws`, `POST /api/v1/files/upload`, `GET /api/v1/files/download/<ticket>`.
  - Every protected route requires **both**:
    1. TLS certificate pinning (`sha256(peerCert.der) == savedCertFp`).
    2. `x-device-id` + `Authorization: Bearer <authToken>` verified in constant time (`subtle::ConstantTimeEq` in Rust; returns `401 Unauthorized` otherwise).

### 3.3 Bidirectional Control Channel (`WSS /api/v1/ws`) & Low-Latency Input (`UDP :45822`)

- **Envelope Schema** (max control frame size `64 KB` / `65536` bytes):
  ```json
  {
    "id": "uuid-v4",
    "type": "domain.action",
    "ts": 1767012345000,
    "payload": {}
  }
  ```
- **Heartbeat & Multi-PC Auto-Reconnect:**
  - `5s` ping interval / `12s` timeout tracks live round-trip `latencyMs` per PC.
  - Exponential backoff reconnect (`1s → 2s → 4s → 8s → 10s` cap).
  - **DHCP IP-Drift Healing:** When a paired PC's IP changes on the router, UDP discovery matches the beacon by `deviceId` + pinned `certFp` and silently updates the session target address.

| Phase | Event `type` | Direction | Payload & Behavior |
| :- | :--- | :--- | :--- |
| 1 | `session.hello` / `session.ack` | Both | Exchanges `capabilities`, `deviceName`, `platform`, `macAddress` |
| 1 | `session.unpair` | Both | Cleanly revokes trust and closes socket immediately |
| 1 | `system.ping` / `system.pong` | Both | Heartbeat & live `latencyMs` probe |
| 2 | `clipboard.push` | Both | `{text, sha256, autoSync}` — `sha256` cache stops echo loops |
| 2 | `clipboard.pull_req` / `clipboard.pull_res` | Both | On-demand fetch of peer's current text clipboard |
| 2 | `url.open` | Both | `{url}` — strictly validated (`http`/`https` only) before launch |
| 3 | `transfer.offer` | Both | `{batchId, files: [{fileId, name, sizeBytes, mimeType}]}` |
| 3 | `transfer.accept` / `transfer.cancel` | Both | Accepts batch or cancels active transfer + deletes `.lanbeam.part` |
| 3 | `transfer.progress` | Both | `{batchId, fileId, bytesSent, totalBytes, speedBps}` |
| 4 | `media.command` | Phone → PC | `{action: play_pause\|next\|prev\|seek_back\|seek_forward\|seek_back_long\|seek_forward_long\|mute_toggle\|volume_set, value?: 0..100}` |
| 4 | `media.state` / `media.state_req` | PC ↔ Phone | `{volumePercent, isMuted, activePlayerName, activePlayerTitle}` |
| 4 | `power.schedule` | Both | `{mode: sleep\|shutdown, durationSec}` |
| 4 | `power.tick` / `power.cancel` | PC ↔ Phone | `{active, mode, remainingSec, endsAtMs}` — synced live countdown |

- **Phase 5 Low-Latency Trackpad Channel (`UDP :45822`):**
  - Compact UTF-8 JSON datagrams (`<= 512 bytes`, delta clamped to `±500`) for relative pointer move (`m`) and scroll (`s`).
  - Authenticated with `HMAC-SHA256(key = authToken, msg = "lanbeam/1|input|{d}|{sid}|{seq}|{t}|{dx}|{dy}")` plus a strict monotonic `seq` anti-replay window verified by Rust's `udp_input_listener.rs`.

### 3.4 Zero-RAM-Bloat Streaming File Transfer (`HTTPS /api/v1/files/*`)

- **Upload (Phone → PC):** `POST /api/v1/files/upload?batchId=<id>&fileId=<id>` with `Content-Type: application/octet-stream` and exact `Content-Length`.
- **Download (PC → Phone):** `GET /api/v1/files/download/<oneTimeTicket>` (single-use ticket bound to `deviceId`, `10 min` TTL).
- **Rust Streaming Pipeline:**
  - Upload: Axum `BodyDataStream` → `tokio::io::BufWriter<tokio::fs::File>`.
  - Download: `tokio::fs::File` → `tokio_util::io::ReaderStream` → Rustls TLS socket.
  - Backpressure keeps memory footprint flat (**`< 4 MB` RAM**) even for **25 GB 4K MKV** files.
- **Crash-Safe Writes:** Writes to `<sanitizedName>.lanbeam.part`, verifies exact byte count against `Content-Length`, then atomically renames (`tokio::fs::rename`) to `<sanitizedName>` (auto-suffixing collisions like `movie (1).mkv`). Cancelling or dropping the connection deletes `.lanbeam.part` immediately.

---

## 4. Security Threat Model & Defenses

| Threat | Risk on Shared Wi-Fi / Hotspot | Defense (Rust Windows Hub + Flutter Android) |
| :--- | :--- | :--- |
| **Passive Wi-Fi sniffing** | Clipboard, tokens, or files read in plaintext | Mandatory **TLS 1.3** (`axum-server` + `rustls` on PC; pinned Dart `SecurityContext` on Android). Zero plaintext data ports. |
| **Active MITM during pairing** | Attacker intercepts `/pair/complete` | QR embeds exact `certFp` (SHA-256 of DER cert) pinned before sending secrets; HMAC-SHA256 binds `pin + nonce + clientCertFp + serverCertFp + clientId`. |
| **Unauthorized LAN probing** | Neighbor or malware scans port `45821` | `x-device-id` + constant-time `Authorization: Bearer <token>` middleware (`subtle::ConstantTimeEq` in Rust) returns `401` on all protected routes & WSS upgrades; `5`-attempt `423` pairing lockout. |
| **Path traversal / malicious filename** | `../../Windows/System32/evil.exe` or `CON.txt` | Rust & Dart `PathSanitizer` strips `/` and `\`, rejects `ParentDir`, null/control chars, and `.`/`..`, neutralizes Windows reserved names (`CON`, `PRN`, `AUX`, `NUL`, `COM1–9`, `LPT1–9`), and asserts canonical containment within the download root. |
| **Malicious `url.open` injection** | `file:///...`, `javascript:`, or shell URI execution | Rust `url::Url::parse` and Dart `Uri.tryParse` strictly allow only `http` / `https` with a non-empty host. |
| **Local credential theft / log leaks** | Raw `authToken` leaked to logs or plain prefs | Windows Credential Manager / DPAPI (`keyring` / `windows` crate) on PC; Android Keystore (`flutter_secure_storage`) on Android. Redacted `fmt::Debug` (Rust) and `toString()` (Dart). |

---

## 5. Minimal Stable Dependencies (`Cargo.toml` & `pubspec.yaml`)

### 5.1 Windows PC Hub (`windows-pc/src-tauri/Cargo.toml` & `windows-pc/package.json`)

| Category | Crates / Packages (Latest Stable Verified at Build Time) | Introduced |
| :--- | :--- | :--- |
| **Desktop Shell & Tray** | `tauri` (`tray-icon`), `tauri-plugin-dialog`, `tauri-plugin-opener`, `tauri-plugin-autostart`, `tauri-plugin-clipboard-manager` | Phase 1–2 |
| **Async & HTTPS / WSS** | `tokio` (`full`), `tokio-util` (`io`, `sync`), `axum` (`ws`), `axum-server` (`tls-rustls`), `tower`, `futures-util` | Phase 1 |
| **LAN UDP & NICs** | `network-interface`, `socket2` | Phase 1 |
| **TLS, Crypto & DPAPI** | `rustls`, `rcgen`, `sha2`, `hmac`, `subtle`, `rand`, `base64`, `hex`, `keyring` (Windows Credential Manager / DPAPI) | Phase 1 |
| **Codecs, QR & URL** | `serde`, `serde_json`, `uuid`, `url`, `thiserror`, `tracing`, `qrcode` | Phase 1–2 |
| **Win32 Media, Audio, Power & Input** | `windows` (Win32 `SendInput`, `EnumWindows`, `WM_COMMAND`, Core Audio `IAudioEndpointVolume`, `SetSuspendState`, `ShellExecuteW`) | Phase 4–6 |
| **System Telemetry (v1.2)** | `sysinfo` (CPU, RAM, disk-free stats) | Phase 6 |
| **Dev / Loopback Testing** | `reqwest` (`rustls-tls`), `tokio-tungstenite` (`rustls-tls-webpki-roots`), `tempfile` | Phase 1 |
| **Frontend Build (`package.json`)** | `vite`, `typescript`, `@tauri-apps/api` (zero heavy JS framework required for optical-glass UI) | Phase 1 |

### 5.2 Android Companion (`pubspec.yaml`)

| Category | Packages (Verified Stable for Android) | Introduced |
| :--- | :--- | :--- |
| **State & DI** | `flutter_bloc: ^9.1.2`, `get_it: ^9.3.0` | Phase 1 |
| **WSS & Networking** | `web_socket_channel: ^3.0.3` (Dart `dart:io` provides TLS/UDP) | Phase 1 |
| **Crypto & Storage** | `crypto: ^3.0.8`, `basic_utils: ^5.8.2`, `flutter_secure_storage: ^11.2.0`, `shared_preferences: ^2.5.3` | Phase 1 |
| **Core Utilities** | `path: ^1.9.1`, `path_provider: ^2.1.7`, `uuid: ^4.5.1`, `collection: ^1.19.1` | Phase 1 |
| **QR Pairing** | `qr_flutter: ^4.1.0`, `mobile_scanner: ^7.5.1` | Phase 1 |
| **Links & Share Sheet** | `url_launcher: ^6.3.3`, `receive_sharing_intent: ^1.9.0` | Phase 2 |
| **File Picker & Open** | `file_picker: ^13.6.3`, `open_filex: ^5.0.0` | Phase 3 |
| **Testing (`dev_dependencies`)** | `mocktail: ^1.0.4`, `bloc_test: ^10.0.0`, `flutter_lints: ^6.0.0` | Phase 1 |

> [!NOTE]
> Once `windows-pc/` replaces the Flutter Windows desktop build, Windows-only Flutter plugins (`window_manager`, `tray_manager`, `desktop_drop`, `win32`) and the legacy `windows/` runner folder can be removed to keep the Android build lean.

---

## 6. Detailed v1.0 Execution Milestones (Phases 1 → 4)

### Design Tokens (Dark-First Optical Glass — Stitch v5 & CSS / Flutter)
- Canvas `#0B0E13` · Card `#131A26` · Elevated `#1B2434` · Border `#263248`
- Primary Pearl CTA `#F5F7FA` · Studio Accents `#06B6D4` / `#00E5FF` · Connected Emerald `#34D399` / `#10B981` · Reconnecting Amber `#F59E0B` · Danger `#EF4444`
- Text Primary `#F8FAFC` · Text Muted `#94A3B8` · Tabular monospace font for IPs, ports, PINs, speeds, and latency.

### Phase 1 — Multi-PC Foundation, LAN Discovery & Secure Pairing
- **Goal & User Flows:** Start local Rust HTTPS/WSS server on Windows, discover peers across Wi-Fi/Hotspot via UDP `:45820`, pair via QR scan or Manual IP+PIN, connect Android simultaneously to **multiple Rust Windows PCs**, switch active target PC in 1 tap, auto-reconnect on drop, unpair/revoke cleanly, and minimize Windows app to system tray with **`Quit LanBeam`**.
- **Stitch UI Gate (`1440×900` Tauri Web UI + `390×844` Android Flutter UI):**
  - *Windows Hub (Tauri v2):* Optical Signal Studio with centered Hub Orb, live hostname/IPv4 chips, `TLS 1.3 Listening` pill, QR + countdown + monospace PIN keycaps, paired devices cards, and footer `Tray Mode Active` + `Quit LanBeam`.
  - *Android Companion (Flutter):* Top **Multi-PC Quick Switcher Horizontal Pill Bar** (`Gaming-PC ● 4ms`, `Work-Laptop ● 8ms`, `HTPC ○ Offline`, `+ Pair PC`), active PC hero card, `Scan PC QR Code` (`>= 48dp`) + `Manual IP & 6-Digit PIN` sheet, and `Discovered PCs` list.
- **Rust Windows Modules (`windows-pc/`):** `core/error.rs`, `core/protocol/*`, `core/security/{cert_service,hmac_verifier,credential_store}.rs`, `core/network/{nic_enumerator,udp_discovery,https_wss_server}.rs`, `core/platform/tray_window.rs`, `commands/pairing_cmd.rs`, `ui/src/views/pairing/`.
- **Flutter Android Modules (`lib/`):** `ApiResult`, `Failure`, `HmacVerifier`, `CertificateService`, `UdpDiscoveryService`, `PeerSessionPool`, `PairingRepo` + `PairingRepoImpl`, `PairingCubit`, `SessionPoolCubit`.
- **Deterministic Tests:**
  - *Rust (`cargo test`):* `hmac_verifier_test.rs`, `tls_pinning_test.rs` (real loopback Axum/Rustls server), `protocol_golden_test.rs` (shared JSON vectors with Dart), `pairing_lockout_integration_test.rs` (`401` unauthenticated, 5-attempt `423` lockout, `401` after unpair).
  - *Dart (`flutter test`):* `hmac_verifier_test.dart`, `certificate_service_tls_test.dart`, `protocol_codec_test.dart`, `multi_pc_pairing_integration_test.dart`, `pairing_cubit_test.dart`, `session_pool_cubit_test.dart`.

### Phase 2 — Two-Way Clipboard & Quick Link Push
- **Goal & User Flows:** 1-tap Push/Pull text clipboard to **Active PC** or **All Online PCs**, per-PC Auto-Sync toggle (with SHA-256 echo-loop guard), `"Send URL to PC"` (opens directly in Brave / default browser), `"Send URL to Phone"`, recent beam history strip, and Android Share Sheet (`receive_sharing_intent`) to share text/URLs from YouTube/Brave straight to a chosen PC.
- **Stitch UI Gate:** Clipboard & Quick Link views on both Windows (Tauri `1440×900`) and Android (Flutter `390×844`), including target chip (`Active PC` vs `All Online PCs`).
- **Rust Windows Modules:** `core/security/url_validator.rs`, `core/platform/clipboard_win.rs`, `tauri-plugin-opener` browser launch, `commands/clipboard_cmd.rs`, `ui/src/views/clipboard/`.
- **Flutter Android Modules:** `UrlValidator`, `ShareIntentService`, `ClipboardRepo` + `ClipboardRepoImpl`, `ClipboardCubit`, `url_launcher`.
- **Deterministic Tests:** URL whitelist tests in Rust and Dart (blocking `file://`, `javascript:`, empty hosts, control chars), SHA-256 echo-loop suppression tests, `clipboard_cubit_test.dart`.

### Phase 3 — High-Speed Streaming File / Photo / APK Drop
- **Goal & User Flows:** Two-way drag-and-drop (Tauri native file drop event on Windows; `file_picker` / Share Sheet on Android), parallel multi-PC sending with per-device progress bars, live `MB/s` speed, instant cancel with `.lanbeam.part` cleanup, configurable PC download folder, Android auto-save to `Download/LanBeam/`, and quick **Open Folder / Install APK** buttons.
- **Stitch UI Gate:** File Drop zone (drag-hover highlight, queued/active/completed/failed states), live speed & progress cards, cancel buttons, and target PC multi-select chips.
- **Rust Windows Modules:** `core/security/path_sanitizer.rs`, `core/network/file_stream_routes.rs` (streaming `BodyDataStream` upload + ticketed `ReaderStream` download), `commands/transfer_cmd.rs`, `ui/src/views/transfer/`.
- **Flutter Android Modules:** `PathSanitizer`, streaming upload/download client, `TransferRepo` + `TransferRepoImpl`, `TransferCubit`.
- **Deterministic Tests:** `path_sanitizer_test.rs` & `path_sanitizer_test.dart` (traversal, NTFS reserved names, collision suffixing, root containment invariant), `streaming_transfer_test.rs` (chunked loopback streaming + cancel `.lanbeam.part` deletion), `transfer_cubit_test.dart`.

### Phase 4 — Universal PC Media & Sleep/Shutdown Remote
- **Goal & User Flows:** Phone remote controlling the **Active PC** (with explicit PC name badge on Power buttons so you never shut down the wrong machine): Play/Pause, Next/Previous, `-5s / +5s / -30s / +30s` Seek, smooth 0–100% Master Volume slider + Mute, active player title indicator, and Sleep/Shutdown countdown timer (`15m`, `30m`, `60m`, `90m`, custom) with synced live timer and 1-tap **Cancel** on both PC and phone.

#### Universal PC Media Player Compatibility Matrix (Rust `windows` Crate)

| Tier | Mechanism | Supported Players | Seek Behavior |
| :- | :--- | :--- | :--- |
| **Tier 1 (Global)** | Win32 `SendInput` (`VK_MEDIA_PLAY_PAUSE`, `VK_MEDIA_NEXT_TRACK`, `VK_MEDIA_PREV_TRACK`) | Spotify, VLC, PotPlayer, MPC-HC/BE, MPV, WMP, **Brave / Chrome / Edge (YouTube, Netflix, Twitch)** | Play/Pause & Next/Prev work globally even when minimized |
| **Tier 2 (Smart Window Target)** | `EnumWindows` + process name detector (`PotPlayer64`, `mpc-hc64`/`mpc-be64`, `vlc`, `mpv`, `kmplayer`, `gom`, browsers) | **PotPlayer**, **MPC-HC/MPC-BE**, **VLC**, **MPV**, **KMPlayer/GOM**, **Browsers** | Direct `WM_COMMAND` / background `HWND` seek for PotPlayer & MPC-HC/BE; targeted `←`/`→` or `J`/`L` key dispatch for VLC, MPV, and browser players |
| **Tier 3 (System Audio & Power)** | Windows Core Audio (`IAudioEndpointVolume` via Rust `windows` crate) + `SetSuspendState` / `shutdown.exe` | **All Windows audio** | Smooth 0–100% master volume & mute + reversible Sleep/Shutdown countdown |

- **Rust Windows Modules:** `core/platform/media_control_win.rs`, `core/platform/power_control_win.rs`, `commands/remote_cmd.rs`, `ui/src/views/remote/`.
- **Flutter Android Modules:** `RemoteRepo` + `RemoteRepoImpl`, `RemoteCubit`, `android_remote_view.dart`.
- **Deterministic Tests:** Rust unit tests for media player router & Tokio-paused power countdown timer (2-way cancel, zero stray tasks); Dart `power_timer_service_test.dart`, `media_player_router_test.dart`, `remote_cubit_test.dart`.

---

## 7. Upcoming Versions Roadmap (`v1.1` → `v2.0` — 100% Offline LAN)

| Version | Phase | Feature Suite | Key Highlights (Rust Windows Hub ↔ Flutter Android) |
| :- | :- | :--- | :--- |
| **`v1.1`** | **Phase 5** | **Couch Trackpad, Air-Scroll & Keyboard** | Tokio low-latency authenticated `UDP :45822` input (`1-finger move/tap`, `2-finger scroll`, right-click, drag) driving Win32 `SendInput`, Unicode typing into Brave/PC, and 1-tap movie hotkeys (*Fullscreen*, *Cycle Subtitles*, *Audio Track*, *Screen Off*). |
| **`v1.2`** | **Phase 6** | **Wake-on-LAN, Audio Output Switcher & HUD** | Tap an offline PC card to send a UDP **WoL Magic Packet** using the MAC saved during pairing; 1-tap Windows output switch via Core Audio (*Speakers / Headphones / HDMI TV*); phone battery alert on PC & PC CPU/RAM/disk-free stats (`sysinfo`) on phone. |
| **`v1.3`** | **Phase 7** | **Call Auto-Pause, OTP Auto-Copy & Ring Phone** | Automatically pause PC movies on incoming Android phone call (optional resume on hang-up); mirror selected notifications with 1-click **2FA/OTP code extraction** on PC; loud **Find My Phone** locator ring even on Silent. |
| **`v1.4`** | **Phase 8** | **Direct PC ↔ PC Rust Mesh & Auto-Backup Rules** | Pair Desktop and Laptop directly with each other using the same `lanbeam/1` protocol; optional watched `"Beam Folder"` on PC and automatic `DCIM/Screenshots` backup when on home Wi-Fi. |
| **`v1.5`** | **Phase 9** | **Zero-Copy File Browser & `HTTP 206` Streaming** | Browse pinned PC folders (e.g., `D:/Movies`) from phone and stream/scrub full-quality video directly over authenticated Axum `HTTP 206 Partial Content` Range requests without copying gigabytes first. |
| **`v2.0`** | **Phase 10** | **Screen Peek, Screenshot Grab & LAN Mic/Cam** | 1-tap PC screenshot grab to phone via Rust DXGI Desktop Duplication, low-FPS live monitor preview, and zero-cable LAN microphone/webcam streaming over local UDP/RTP (WASAPI). |

---

## 8. Environment Readiness Checklist (Verified on This Machine)

| Component | Status | Notes |
| :--- | :--- | :--- |
| **Flutter / Dart SDK** | ✅ Ready | Flutter `3.47.0` (stable) · Dart `3.13.0` — Android Companion |
| **Node.js Runtime** | ✅ Ready | Node.js `v24.13.1` — Tauri v2 frontend asset bundler (`vite`) |
| **GitHub Repo** | ✅ Ready | `https://github.com/blackjoker94/lan_beam` (`PUBLIC`) |
| **Android SDK / JDK** | ⚠️ Licenses pending | Android SDK `36.1.0` · OpenJDK `21` installed |
| **Rust Toolchain (`rustup` / `cargo` / `rustc`)** | ✅ Ready | Installed at `%USERPROFILE%\.cargo\bin` — compiles `windows-pc/src-tauri/` |
| **MSVC C++ Build Tools & Windows SDK** | ✅ Ready | Required by Rust `x86_64-pc-windows-msvc` linker and Tauri v2 Windows builds |
| **Tauri v2 CLI** | ✅ Ready | `tauri-cli 2.13.1` available via `npx tauri` in `windows-pc/` |

> [!WARNING]
> **One-time commands before building native apps on this PC** (not needed for `flutter analyze` or Dart VM `flutter test`):
> ```powershell
> # 1. Install Visual Studio 2022 C++ Build Tools + Windows SDK (required by Rust MSVC & Tauri v2):
> winget install Microsoft.VisualStudio.2022.BuildTools --override "--wait --passive --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
>
> # 2. Install Rust toolchain (rustup, cargo, rustc):
> winget install Rustlang.Rustup
>
> # 3. Install Tauri v2 CLI (after restarting terminal so cargo is on PATH):
> cargo install tauri-cli --version "^2.0.0" --locked
>
> # 4. Accept remaining Android SDK licenses:
> flutter doctor --android-licenses
> ```

---

## 9. Verified Stitch v5 Screen Blueprint Directory (`v1.0` → `v2.1`)

All 10 screens share the **v5 Flagship Optical Glass & Live Signal Studio** design system (`#0B0E13` canvas, dual emerald-teal + sapphire studio lighting, radial micro-dot matrix, frosted smoked glass with top specular rims, pearl-white `#F5F7FA` primary CTAs, luminous `#34D399` live signal LEDs, zero left sidebar, dead-center hub orbs) inside Stitch project **LanBeam** (`https://stitch.google.com/projects/2749999077328415221`):

| Version / Phase | Platform | Screen | Viewport | Stitch Node ID |
| :--- | :--- | :--- | :--- | :--- |
| **`v1.0` · Phase 1** | Windows (Rust + Tauri v2) | Hub — Optical Signal Studio (Dead-Center Orb + QR + Keycaps) | `1440×900` | `node_5717891256577348030` |
| **`v1.0` · Phase 1** | Android (Flutter) | Companion — Presence & Live Beam Stage | `390×844` | `node_1506069583874864030` |
| **`v1.0` · Phase 2** | Windows (Rust + Tauri v2) | Clipboard Beam & Quick URL Links | `1440×900` | `node_10821876821510472034` |
| **`v1.0` · Phase 3** | Windows (Rust + Tauri v2) | Streaming File Drop & Transfer Pipeline | `1440×900` | `node_15057372400460511221` |
| **`v1.0` · Phases 2–3** | Android (Flutter) | Clipboard, URL Beam & File Drop | `390×844` | `node_9268944726225930266` |
| **`v1.0` · Phase 4** | Android (Flutter) | Universal Media & Sleep/Shutdown Remote | `390×844` | `node_10045098201744671919` |
| **`v1.1` · Phase 5** | Android (Flutter) | Couch Trackpad, Air-Scroll & Movie Hotkeys | `390×844` | `node_7775939117620789140` |
| **`v1.2–v1.3` · Phases 6–7** | Windows (Rust + Tauri v2) | System HUD, Audio Switcher, WoL & Smart Continuity (OTP) | `1440×900` | `node_4229042290316704004` |
| **`v1.5–v2.0` · Phases 9–10** | Android (Flutter) | Zero-Copy Movie Browser (`HTTP 206`), Screen Peek & LAN Cam | `390×844` | `node_8684097936684353055` |
| **`v1.4–v2.0` · Phases 8–10** | Windows (Rust + Tauri v2) | PC↔PC Mesh, Auto-Backup & Live Session Console | `1440×900` | `node_5128952376755477010` |
| **`v2.1` · Features 1.1/1.4/1.5/2.6** | Windows (Rust + Tauri v2) | Windows Studio v2.1 (Private Listening, Image Clipboard, Folder/Resume, Macro Deck) | `1440×900` | `node_9165731628876716410` |
| **`v2.1` · Features 1.1/1.4/1.5/2.6** | Android (Flutter) | Android Companion v2.1 (Private Listening, Image Clipboard, Folder/Resume, Macro Deck) | `390×844` | `node_8198737101661932972` |
| **`v2.2` · Phase 12** | Android (Flutter + Native) | Android Companion v2.2 (Background Bridge, Lock-Screen Remote, Quick Settings Tiles & Wake PC Screen) | `390×844` | `node_15709031321377524620` |
| **`v2.2` · Phase 12** | Windows (Rust + Tauri v2) | Windows Studio v2.2 (Auto-Start Minimized & Wake Screen Hotkey) | `1440×900` | `node_1542527479591432457` |

### `v2.1` Summary
- **1.1 Private Listening (`PC Audio → Phone`)**: WASAPI Loopback → framed `LBA1` stereo 16-bit LE PCM (`48 kHz`) over pinned TLS 1.3 (`GET /api/v1/audio/listen`) → Android `AudioTrack` with bounded drop-oldest queue.
- **1.4 Image & Screenshot Clipboard Sync**: Memory-only lossless PNG sync (`POST /api/v1/clipboard/image`, `GET /api/v1/clipboard/image/current`, `GET /api/v1/clipboard/image/{imageId}`) with Win32 `CF_DIB`/`"PNG"` clipboard support and Android `LanBeamClipboardFileProvider`.
- **1.5 Resumable Transfers & Whole-Folder Drop**: Preserved sanitized `relativePath` directory trees, byte-offset resume (`?offset=<N>` uploads / RFC 9110 `Range: bytes=<N>-` `206` downloads), and immediate `.lanbeam.part` cleanup on explicit `Cancel`.
- **2.6 Custom Macro Deck**: PC-owned, DPAPI-persisted customizable tiles (`KeyChord`, whitelisted `.exe`/`.lnk` `LaunchApp`, `http`/`https` `OpenUrl`, `SystemAction`) synced read-only to Android (`input.macros`, no raw paths) and triggered strictly by ID (`input.macro_trigger`).

### `v2.2` Summary
- **Always-On Background Bridge (`LanBeamBridgeService`)**: Persistent Android `connectedDevice|mediaPlayback` foreground service keeping pinned TLS WSS, Private Listening `AudioTrack`, Call Auto-Pause, 2FA/OTP mirroring, and Find My Phone alive when the screen locks or app is backgrounded.
- **Lock-Screen Media Remote & Volume Rocker**: Framework `MediaSession` + `Notification.MediaStyle` (`-5s`, `Play/Pause`, `+5s`, `Mute`, `Stop Audio` / `Wake Screen`) and opt-in `VolumeProvider` hardware volume rocker → PC volume (`±5%`, with `MainActivity.onKeyDown` fallback).
- **4 Android Quick Settings Tiles (`TileService`)**: `PC Play/Pause`, `Private Listen`, `Beam Clipboard` (window-focus safe), and `Wake PC / Screen` (wakes display when online, sends WoL when offline with saved MAC).
- **Tactile Wake PC Screen with Vibrate**: Prominent **`Wake PC Screen`** button on Media Remote and Couch Trackpad firing a distinct haptic pulse (`HapticFeedback.heavyImpact()` + native `Vibrator`/`VibrationEffect`) and sending `input.hotkey` `"screen_wake"` (`SetThreadExecutionState` + `SC_MONITORPOWER -1` + zero-net `SendInput` mouse jiggle).
- **Windows Auto-Start Minimized to Tray**: `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\LanBeam` with `--minimized`, `tauri.conf.json` `visible: false`, tray `CheckMenuItem`, and bottom dock `Auto-Start` toggle.
