/// Shared wire protocol constants for `lanbeam/1`.
abstract final class ProtocolConstants {
  static const String protocolVersion = 'lanbeam/1';
  static const String qrScheme = 'lanbeam';
  static const String qrHost = 'pair';
  static const String qrVersion = '1';

  static const int discoveryPort = 45820;
  static const int defaultHttpsPort = 45821;
  static const int inputUdpPort = 45822;
  static const int mediaUdpPort = 45823;
  static const int wolUdpPort = 9;
  static const String multicastAddress = '239.255.76.66';

  static const int maxDiscoveryPacketBytes = 1024;
  static const int maxUdpInputPacketBytes = 512;
  static const int maxInputTextLength = 512;
  static const int maxPointerDelta = 500;
  static const int lowBatteryAlertThreshold = 20;
  static const int maxAudioEndpoints = 32;
  static const int maxMirroredNotificationLength = 512;
  static const int maxMirroredOtpHistory = 10;
  static const int maxLocatorRingDurationSec = 60;
  static const int defaultLocatorRingDurationSec = 20;
  static const int maxBackupManifestFiles = 200;
  static const int maxSyncRules = 24;
  static const int maxSyncedHashesPerRule = 5000;
  static const int maxMeshActivityLog = 50;
  static const int maxPinnedMediaRoots = 16;
  static const int maxBrowseEntries = 500;
  static const int maxBrowseRelPathLen = 1024;
  static const int maxScreenPeekFps = 5;
  static const int defaultScreenPeekFps = 2;
  static const int minCaptureMaxWidth = 320;
  static const int maxCaptureMaxWidth = 3840;
  static const int defaultPeekMaxWidth = 720;
  static const int defaultScreenshotMaxWidth = 1920;
  static const int maxCamFrameBytes = 1048576;
  static const int maxMicUdpPacketBytes = 1400;
  static const int maxMicHttpChunkBytes = 32768;
  static const int micSampleRateHz = 16000;
  static const int micChannels = 1;
  static const int micBitsPerSample = 16;
  static const int maxQrUriLength = 2048;
  static const int maxWsFrameBytes = 65536;
  static const int maxUrlLength = 4096;

  static const Duration discoveryPruneAfter = Duration(seconds: 15);
  static const Duration discoveryBroadcastInterval = Duration(seconds: 3);

  static const Duration pairingSessionTtl = Duration(seconds: 120);
  static const int pairingMaxAttempts = 5;
  static const int pinLength = 6;

  static const Duration wsPingInterval = Duration(seconds: 5);
  static const Duration wsPongTimeout = Duration(seconds: 12);

  static const List<Duration> reconnectBackoffSchedule = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 10),
  ];

  static const List<String> phase1Capabilities = ['pairing.v1'];
  static const List<String> supportedCapabilities = [
    'pairing.v1',
    'clipboard.v1',
    'url.v1',
    'transfer.v1',
    'remote.media.v1',
    'remote.power.v1',
    'input.trackpad.v1',
    'input.keyboard.v1',
    'hud.telemetry.v1',
    'hud.audio.v1',
    'wol.v1',
    'continuity.call.v1',
    'continuity.otp.v1',
    'continuity.locator.v1',
    'mesh.pc.v1',
    'backup.auto.v1',
    'stream.http206.v1',
    'capture.screen.v1',
    'capture.mic.v1',
    'capture.cam.v1',
    'audio.listen.v1',
    'clipboard.image.v1',
    'transfer.resume.v1',
    'transfer.folder.v1',
    'input.macros.v1',
    'input.screen_wake.v1',
  ];

  // HTTP Headers (lowercase for shelf/dart:io lookup consistency)
  static const String headerDeviceId = 'x-device-id';
  static const String headerAuthorization = 'authorization';
  static const String bearerPrefix = 'Bearer ';

  // HTTP Routes
  static const String routeInfo = '/api/v1/info';
  static const String routePairComplete = '/api/v1/pair/complete';
  static const String routePing = '/api/v1/ping';
  static const String routeUnpair = '/api/v1/unpair';
  static const String routeWs = '/api/v1/ws';
  static const String routeFilesUpload = '/api/v1/files/upload';
  static const String routeFilesDownloadPrefix = '/api/v1/files/download/';
  static const String routeStreamRoots = '/api/v1/stream/roots';
  static const String routeStreamBrowse = '/api/v1/stream/browse';
  static const String routeStreamFile = '/api/v1/stream/file';
  static const String routeCaptureDisplays = '/api/v1/capture/displays';
  static const String routeCaptureScreenshot = '/api/v1/capture/screenshot';
  static const String routeCapturePeek = '/api/v1/capture/peek';
  static const String routeCaptureCamFrame = '/api/v1/capture/cam/frame';
  static const String routeCaptureMicChunk = '/api/v1/capture/mic/chunk';
  static const String routeAudioListen = '/api/v1/audio/listen';
  static const String routeClipboardImage = '/api/v1/clipboard/image';
  static const String routeClipboardImageCurrent =
      '/api/v1/clipboard/image/current';
  static const String routeClipboardImagePrefix = '/api/v1/clipboard/image/';

  // WebSocket Control Event Types
  static const String eventSessionHello = 'session.hello';
  static const String eventSessionAck = 'session.ack';
  static const String eventSessionUnpair = 'session.unpair';
  static const String eventSystemPing = 'system.ping';
  static const String eventSystemPong = 'system.pong';

  // Phase 2: Clipboard & Quick URL Beam Events
  static const String eventClipboardPush = 'clipboard.push';
  static const String eventClipboardPullReq = 'clipboard.pull_req';
  static const String eventClipboardPullRes = 'clipboard.pull_res';
  static const String eventUrlOpen = 'url.open';

  // Phase 3: High-Speed Streaming File Transfer Events
  static const String eventTransferOffer = 'transfer.offer';
  static const String eventTransferAccept = 'transfer.accept';
  static const String eventTransferCancel = 'transfer.cancel';
  static const String eventTransferProgress = 'transfer.progress';

  static const String transferPartSuffix = '.lanbeam.part';
  static const Duration transferTicketTtl = Duration(minutes: 10);
  static const Duration transferUploadSlotTtl = Duration(minutes: 15);

  // Phase 4: Universal PC Media & Sleep/Shutdown Remote Events
  static const String eventMediaCommand = 'media.command';
  static const String eventMediaState = 'media.state';
  static const String eventMediaStateReq = 'media.state_req';
  static const String eventPowerSchedule = 'power.schedule';
  static const String eventPowerTick = 'power.tick';
  static const String eventPowerCancel = 'power.cancel';

  static const int maxPowerTimerSeconds = 86400; // 24 hours

  // Phase 5: Couch Trackpad, Air-Scroll, Keyboard & Movie Hotkeys Events
  static const String eventInputUdpReq = 'input.udp_req';
  static const String eventInputUdpReady = 'input.udp_ready';
  static const String eventInputPointerMove = 'input.pointer_move';
  static const String eventInputPointerClick = 'input.pointer_click';
  static const String eventInputScroll = 'input.scroll';
  static const String eventInputKeyText = 'input.key_text';
  static const String eventInputKeySpecial = 'input.key_special';
  static const String eventInputHotkey = 'input.hotkey';

  // Phase 6: Wake-on-LAN, Audio Output Switcher & System HUD Events
  static const String eventHudTelemetry = 'hud.telemetry';
  static const String eventHudTelemetryReq = 'hud.telemetry_req';
  static const String eventHudBattery = 'hud.battery';
  static const String eventAudioEndpoints = 'audio.endpoints';
  static const String eventAudioSwitch = 'audio.switch';

  // Phase 7: Call Auto-Pause, OTP Mirror & Find My Phone Events
  static const String eventCallState = 'continuity.call_state';
  static const String eventNotificationMirror = 'continuity.notification';
  static const String eventLocatorRing = 'continuity.locator_ring';
  static const String eventLocatorState = 'continuity.locator_state';

  // Phase 8: Direct PC <-> PC Mesh & Auto-Backup Rules Events
  static const String eventBackupManifestReq = 'backup.manifest_req';
  static const String eventBackupManifestRes = 'backup.manifest_res';
  static const String eventBackupStatus = 'backup.status';

  // Phase 9: Zero-Copy File Browser & HTTP 206 Streaming Events
  static const String eventStreamSessions = 'stream.sessions';

  // Phase 10: Screen Peek, Screenshot Grab & LAN Mic/Cam Events (v2.0)
  static const String eventCaptureMicReq = 'capture.mic_req';
  static const String eventCaptureMicReady = 'capture.mic_ready';
  static const String eventCaptureMicStop = 'capture.mic_stop';
  static const String eventCaptureCamStop = 'capture.cam_stop';
  static const String eventCaptureState = 'capture.state';

  // v2.1: Private Listening, Image Clipboard, Resumable/Folder Transfer & Macro Deck
  static const int audioListenSampleRateHz = 48000;
  static const int audioListenChannels = 2;
  static const int audioListenBitsPerSample = 16;
  static const int maxAudioFramePcmBytes = 15360;
  static const int maxClipboardImageBytes = 10 * 1024 * 1024;
  static const int maxClipboardImageCache = 10;
  static const int maxTransferRelPathLen = 512;
  static const int maxTransferRelPathDepth = 16;
  static const int maxCustomMacros = 24;
  static const int maxMacroLabelLen = 32;

  static const String eventCaptureAudioStop = 'capture.audio_stop';
  static const String eventClipboardImageReady = 'clipboard.image_ready';
  static const String eventClipboardImagePullReq = 'clipboard.image_pull_req';
  static const String eventClipboardImagePullRes = 'clipboard.image_pull_res';
  static const String eventTransferResumeReq = 'transfer.resume_req';
  static const String eventTransferResumeAck = 'transfer.resume_ack';
  static const String eventInputMacrosReq = 'input.macros_req';
  static const String eventInputMacros = 'input.macros';
  static const String eventInputMacroTrigger = 'input.macro_trigger';
  static const String eventInputMacroAck = 'input.macro_ack';

  /// Strict 64-character lowercase hexadecimal SHA-256 fingerprint pattern.
  static final RegExp sha256HexRegex = RegExp(r'^[0-9a-f]{64}$');

  /// Strict 6-digit PIN pattern.
  static final RegExp pinRegex = RegExp(r'^\d{6}$');

  /// Strict IPv4 validation helper (0..255 octets, no leading whitespace).
  static bool isValidIpv4(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return false;
    final parts = trimmed.split('.');
    if (parts.length != 4) return false;
    for (final part in parts) {
      if (part.isEmpty || part.length > 3) return false;
      final octet = int.tryParse(part);
      if (octet == null || octet < 0 || octet > 255) return false;
      if (part.length > 1 && part.startsWith('0')) return false;
    }
    return true;
  }

  /// Validates TCP/UDP port range.
  static bool isValidPort(int port) => port >= 1 && port <= 65535;
}
