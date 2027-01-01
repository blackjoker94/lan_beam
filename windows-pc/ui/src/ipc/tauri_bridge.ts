import { getVersion } from "@tauri-apps/api/app";
import { invoke } from "@tauri-apps/api/core";
import { listen, type UnlistenFn } from "@tauri-apps/api/event";

export async function getAppVersion(): Promise<string> {
  try {
    const version = await getVersion();
    return version.trim() || "1.0.0";
  } catch {
    return "1.0.0";
  }
}

export interface LocalDeviceInfo {
  deviceId: string;
  deviceName: string;
  platform: string;
  certFingerprint: string;
  localIpv4s: string[];
  httpsPort: number;
  isServerListening: boolean;
  capabilities: string[];
  macAddress: string | null;
}

export interface PairingSessionView {
  qrUri: string;
  qrSvg: string;
  pin: string;
  expiresAtMs: number;
  ttlSeconds: number;
  failedAttempts: number;
  maxAttempts: number;
  isLocked: boolean;
}

export interface TrustedDevice {
  deviceId: string;
  deviceName: string;
  platform: string;
  certFingerprint: string;
  shortFingerprint: string;
  lastKnownHost: string;
  lastKnownPort: number;
  capabilities: string[];
  macAddress: string | null;
  pairedAtMs: number;
  lastSeenAtMs: number;
  outboundMesh: boolean;
}

export type PeerConnectionStatus =
  | "connected"
  | "connecting"
  | "reconnecting"
  | "unauthorized"
  | "disconnected";

export interface PeerSessionView {
  device: TrustedDevice;
  status: PeerConnectionStatus;
  latencyMs: number | null;
  isActiveTarget: boolean;
}

export interface DiscoveredPeer {
  deviceId: string;
  deviceName: string;
  platform: string;
  host: string;
  httpsPort: number;
  certFingerprint: string;
  capabilities: string[];
  macAddress: string | null;
  isPaired: boolean;
  lastSeenAtMs: number;
}

export interface HubSnapshot {
  localInfo: LocalDeviceInfo | null;
  activeSession: PairingSessionView | null;
  peerSessions: PeerSessionView[];
  discoveredPeers: DiscoveredPeer[];
  activeTargetDeviceId: string | null;
  lastError: string | null;
  autostartEnabled: boolean;
}

export interface IpcError {
  code: string;
  message: string;
}

export function formatIpcError(err: unknown): string {
  if (typeof err === "object" && err !== null && "message" in err) {
    const msg = (err as { message?: unknown }).message;
    if (typeof msg === "string" && msg.trim().length > 0) return msg;
  }
  if (typeof err === "string" && err.trim().length > 0) return err;
  return "Unexpected error communicating with LanBeam hub.";
}

export async function getHubSnapshot(): Promise<HubSnapshot> {
  return invoke<HubSnapshot>("get_hub_snapshot");
}

export async function openPairingSession(): Promise<PairingSessionView> {
  return invoke<PairingSessionView>("open_pairing_session");
}

export async function closePairingSession(): Promise<void> {
  return invoke<void>("close_pairing_session");
}

export async function refreshDiscovery(): Promise<void> {
  return invoke<void>("refresh_discovery");
}

export async function unpairDevice(deviceId: string): Promise<void> {
  return invoke<void>("unpair_device", { deviceId });
}

export async function selectActiveTarget(deviceId: string): Promise<void> {
  return invoke<void>("select_active_target", { deviceId });
}

export async function setAutostartEnabled(enabled: boolean): Promise<boolean> {
  return invoke<boolean>("set_autostart_enabled", { enabled });
}

export async function quitApp(): Promise<void> {
  return invoke<void>("quit_app");
}

export async function onHubStateChanged(
  handler: (snapshot: HubSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<HubSnapshot>("hub://state-changed", (event) => {
    handler(event.payload);
  });
}

// Phase 2: Clipboard Beam & Quick URL Links

export type BeamItemKind = "text" | "url" | "image";
export type BeamDirection = "incoming" | "outgoing";

export type BeamTarget =
  | { type: "active"; deviceId: string | null }
  | { type: "allOnline" };

export interface ClipboardBeamItem {
  id: string;
  kind: BeamItemKind;
  direction: BeamDirection;
  content: string;
  sha256: string;
  peerDeviceId: string;
  peerDeviceName: string;
  timestampMs: number;
  isAutoSync: boolean;
  isBroadcast: boolean;
  recipientCount: number;
  imageId?: string | null;
  imageWidth?: number | null;
  imageHeight?: number | null;
  imageSizeBytes?: number | null;
  thumbnailBase64?: string | null;
}

export interface ClipboardSnapshot {
  history: ClipboardBeamItem[];
  autoSyncPeerIds: string[];
}

export async function getClipboardSnapshot(): Promise<ClipboardSnapshot> {
  return invoke<ClipboardSnapshot>("get_clipboard_snapshot");
}

export async function readLocalClipboard(): Promise<string | null> {
  return invoke<string | null>("read_local_clipboard");
}

export async function copyTextLocally(text: string): Promise<void> {
  return invoke<void>("copy_text_locally", { text });
}

export async function pushClipboard(
  text: string,
  target: BeamTarget,
): Promise<ClipboardBeamItem> {
  return invoke<ClipboardBeamItem>("push_clipboard", { text, target });
}

export async function pullClipboard(
  peerDeviceId: string | null,
): Promise<ClipboardBeamItem> {
  return invoke<ClipboardBeamItem>("pull_clipboard", { peerDeviceId });
}

export async function sendUrl(
  url: string,
  target: BeamTarget,
): Promise<ClipboardBeamItem> {
  return invoke<ClipboardBeamItem>("send_url", { url, target });
}

export async function openUrlLocally(url: string): Promise<void> {
  return invoke<void>("open_url_locally", { url });
}

export async function setAutoSync(
  peerDeviceId: string,
  enabled: boolean,
): Promise<void> {
  return invoke<void>("set_auto_sync", { peerDeviceId, enabled });
}

export async function clearClipboardHistory(): Promise<void> {
  return invoke<void>("clear_clipboard_history");
}

export async function pushClipboardImage(
  target: BeamTarget,
): Promise<ClipboardBeamItem> {
  return invoke<ClipboardBeamItem>("push_clipboard_image", { target });
}

export async function pullClipboardImage(
  peerDeviceId: string | null,
): Promise<ClipboardBeamItem> {
  return invoke<ClipboardBeamItem>("pull_clipboard_image", { peerDeviceId });
}

export async function copyImageLocally(imageId: string): Promise<void> {
  return invoke<void>("copy_image_locally", { imageId });
}

export async function hasLocalClipboardImage(): Promise<boolean> {
  return invoke<boolean>("has_local_clipboard_image");
}

export async function onClipboardStateChanged(
  handler: (snapshot: ClipboardSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<ClipboardSnapshot>("clipboard://state-changed", (event) => {
    handler(event.payload);
  });
}

// Phase 3: High-Speed Streaming File / Photo / APK Drop

export type TransferDirection = "incoming" | "outgoing";

export type TransferStatus =
  | "queued"
  | "awaitingAccept"
  | "transferring"
  | "paused"
  | "completed"
  | "cancelled"
  | "failed";

export interface OfferedFileMeta {
  transferId: string;
  fileName: string;
  relativePath?: string | null;
  sizeBytes: number;
  mimeType: string;
  downloadTicket?: string;
}

export interface IncomingTransferOffer {
  batchId: string;
  peerDeviceId: string;
  peerDeviceName: string;
  files: OfferedFileMeta[];
  totalBytes: number;
  timestampMs: number;
}

export interface TransferItem {
  transferId: string;
  batchId: string;
  direction: TransferDirection;
  status: TransferStatus;
  fileName: string;
  relativePath?: string | null;
  mimeType: string;
  peerDeviceId: string;
  peerDeviceName: string;
  bytesTransferred: number;
  totalBytes: number;
  speedBytesPerSec: number;
  etaSeconds: number | null;
  resumable?: boolean;
  savedPath: string | null;
  sha256: string | null;
  errorMessage: string | null;
  createdAtMs: number;
  updatedAtMs: number;
}

export interface TransferSnapshot {
  downloadDirectory: string;
  pendingOffers: IncomingTransferOffer[];
  items: TransferItem[];
  activeCount: number;
  totalSpeedBytesPerSec: number;
}

export async function getTransferSnapshot(): Promise<TransferSnapshot> {
  return invoke<TransferSnapshot>("get_transfer_snapshot");
}

export async function pickAndSendFiles(target: BeamTarget): Promise<number> {
  return invoke<number>("pick_and_send_files", { target });
}

export async function pickAndSendFolder(target: BeamTarget): Promise<number> {
  return invoke<number>("pick_and_send_folder", { target });
}

export async function sendFilePaths(
  paths: string[],
  target: BeamTarget,
): Promise<number> {
  return invoke<number>("send_file_paths", { paths, target });
}

export async function acceptIncomingOffer(batchId: string): Promise<void> {
  return invoke<void>("accept_incoming_offer", { batchId });
}

export async function declineIncomingOffer(batchId: string): Promise<void> {
  return invoke<void>("decline_incoming_offer", { batchId });
}

export async function cancelTransfer(transferId: string): Promise<void> {
  return invoke<void>("cancel_transfer", { transferId });
}

export async function resumeTransfer(transferId: string): Promise<void> {
  return invoke<void>("resume_transfer", { transferId });
}

export async function changeDownloadDirectory(): Promise<string> {
  return invoke<string>("change_download_directory");
}

export async function openTransferFile(transferId: string): Promise<void> {
  return invoke<void>("open_transfer_file", { transferId });
}

export async function showTransferInFolder(transferId: string): Promise<void> {
  return invoke<void>("show_transfer_in_folder", { transferId });
}

export async function clearCompletedTransfers(): Promise<void> {
  return invoke<void>("clear_completed_transfers");
}

export async function onTransferStateChanged(
  handler: (snapshot: TransferSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<TransferSnapshot>("transfer://state-changed", (event) => {
    handler(event.payload);
  });
}

export async function onTransferDragState(
  handler: (isDragging: boolean) => void,
): Promise<UnlistenFn> {
  return listen<boolean>("transfer://drag-state", (event) => {
    handler(event.payload);
  });
}

export async function onTransferFilesDropped(
  handler: (paths: string[]) => void,
): Promise<UnlistenFn> {
  return listen<string[]>("transfer://files-dropped", (event) => {
    handler(event.payload);
  });
}

// Phase 4: Universal PC Media & Sleep/Shutdown Remote

export type MediaAction =
  | "play_pause"
  | "next"
  | "prev"
  | "seek_back"
  | "seek_forward"
  | "seek_back_long"
  | "seek_forward_long"
  | "mute_toggle"
  | "volume_set";

export type PowerMode = "sleep" | "shutdown";

export interface RemoteMediaSnapshot {
  volumePercent: number;
  isMuted: boolean;
  activePlayerName: string;
  activePlayerTitle: string;
  playerKind: string;
}

export interface PowerTimerSnapshot {
  active: boolean;
  mode?: PowerMode | null;
  remainingSec: number;
  endsAtMs?: number | null;
}

export interface RemoteSnapshot {
  media: RemoteMediaSnapshot;
  power: PowerTimerSnapshot;
}

export async function getRemoteSnapshot(): Promise<RemoteSnapshot> {
  return invoke<RemoteSnapshot>("get_remote_snapshot");
}

export async function refreshRemoteState(): Promise<RemoteSnapshot> {
  return invoke<RemoteSnapshot>("refresh_remote_state");
}

export async function executeMediaCommand(
  action: MediaAction,
  volumePercent: number | null = null,
): Promise<RemoteSnapshot> {
  return invoke<RemoteSnapshot>("execute_media_command", {
    action,
    volumePercent,
  });
}

export async function schedulePowerTimer(
  mode: PowerMode,
  durationSec: number,
): Promise<RemoteSnapshot> {
  return invoke<RemoteSnapshot>("schedule_power_timer", { mode, durationSec });
}

export async function cancelPowerTimer(): Promise<RemoteSnapshot> {
  return invoke<RemoteSnapshot>("cancel_power_timer");
}

export async function onRemoteStateChanged(
  handler: (snapshot: RemoteSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<RemoteSnapshot>("remote://state-changed", (event) => {
    handler(event.payload);
  });
}

// Phase 5: Couch Trackpad, Air-Scroll, Keyboard & Movie Hotkeys

export type InputTransportMode = "wssFallback" | "udpFastPath";

export type InputMovieHotkey =
  | "fullscreen"
  | "subtitles"
  | "audio_track"
  | "screen_off"
  | "screen_wake";

export type MacroModifier = "ctrl" | "shift" | "alt" | "win";

export type SystemMacroKind =
  | "lockPc"
  | "screenOff"
  | "wakeScreen"
  | "toggleMute"
  | "snippingTool"
  | "displaySwitch"
  | "taskManager";

export type MacroAction =
  | {
      kind: "keyChord";
      virtualKey: number;
      modifiers: MacroModifier[];
      keyLabel: string;
    }
  | {
      kind: "launchApp";
      exePath: string;
      args: string[];
    }
  | {
      kind: "openUrl";
      url: string;
    }
  | {
      kind: "systemAction";
      action: SystemMacroKind;
    };

export interface CustomMacro {
  id: string;
  label: string;
  icon: string;
  accent: string;
  action: MacroAction;
}

export interface InputSnapshot {
  transportMode: InputTransportMode;
  udpPort: number | null;
  eventsHandledCount: number;
  lastEventSummary: string;
  macros: CustomMacro[];
}

export async function getInputSnapshot(): Promise<InputSnapshot> {
  return invoke<InputSnapshot>("get_input_snapshot");
}

export async function triggerMovieHotkey(
  hotkey: InputMovieHotkey,
): Promise<InputSnapshot> {
  return invoke<InputSnapshot>("trigger_movie_hotkey", { hotkey });
}

export async function upsertCustomMacro(
  macroDef: CustomMacro,
): Promise<InputSnapshot> {
  return invoke<InputSnapshot>("upsert_custom_macro", { macroDef });
}

export async function deleteCustomMacro(
  macroId: string,
): Promise<InputSnapshot> {
  return invoke<InputSnapshot>("delete_custom_macro", { macroId });
}

export async function resetDefaultMacros(): Promise<InputSnapshot> {
  return invoke<InputSnapshot>("reset_default_macros");
}

export async function triggerCustomMacro(
  macroId: string,
): Promise<InputSnapshot> {
  return invoke<InputSnapshot>("trigger_custom_macro", { macroId });
}

export async function pickMacroExecutable(): Promise<string | null> {
  return invoke<string | null>("pick_macro_executable");
}

export async function onInputStateChanged(
  handler: (snapshot: InputSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<InputSnapshot>("input://state-changed", (event) => {
    handler(event.payload);
  });
}

// Phase 6: Wake-on-LAN, Audio Output Switcher & System HUD

export type AudioEndpointCategory =
  | "speakers"
  | "headphones"
  | "hdmi_tv"
  | "bluetooth"
  | "usb"
  | "other";

export interface HostTelemetrySnapshot {
  cpuPercent: number;
  ramUsedMb: number;
  ramTotalMb: number;
  diskFreeGb: number;
  diskTotalGb: number;
  uptimeSec: number;
  hostLabel: string;
}

export interface PeerBatterySnapshot {
  deviceId: string;
  deviceName: string;
  percent: number;
  isCharging: boolean;
  isLowBattery: boolean;
}

export interface AudioOutputDevice {
  id: string;
  name: string;
  category: AudioEndpointCategory;
  isDefault: boolean;
}

export interface HudSnapshot {
  telemetry: HostTelemetrySnapshot;
  audioOutputs: AudioOutputDevice[];
  peerBatteries: PeerBatterySnapshot[];
}

export async function getHudSnapshot(): Promise<HudSnapshot> {
  return invoke<HudSnapshot>("get_hud_snapshot");
}

export async function refreshHud(): Promise<HudSnapshot> {
  return invoke<HudSnapshot>("refresh_hud");
}

export async function switchAudioOutput(
  endpointId: string,
): Promise<HudSnapshot> {
  return invoke<HudSnapshot>("switch_audio_output", { endpointId });
}

export async function wakeDevice(
  macAddress: string,
  lastKnownHost: string | null = null,
): Promise<number> {
  return invoke<number>("wake_device", { macAddress, lastKnownHost });
}

export async function onHudStateChanged(
  handler: (snapshot: HudSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<HudSnapshot>("hud://state-changed", (event) => {
    handler(event.payload);
  });
}

// Phase 7: Call Auto-Pause, OTP Auto-Copy & Find My Phone (Smart Continuity)

export type PhoneCallState = "idle" | "ringing" | "offhook";

export interface MirroredNotification {
  id: string;
  appName: string;
  title: string;
  body: string;
  otpCode?: string | null;
  formattedOtp?: string | null;
  peerDeviceId: string;
  peerDeviceName: string;
  receivedAtMs: number;
}

export interface ContinuitySettings {
  autoPauseOnCall: boolean;
  autoResumeAfterCall: boolean;
  autoCopyOtp: boolean;
}

export interface ContinuityStatus {
  activeCallState: PhoneCallState;
  activeCallPeerName?: string | null;
  pausedByCall: boolean;
  isPhoneRinging: boolean;
  ringingPeerDeviceId?: string | null;
  latestOtp?: string | null;
  latestOtpFormatted?: string | null;
}

export interface ContinuitySnapshot {
  settings: ContinuitySettings;
  status: ContinuityStatus;
  notifications: MirroredNotification[];
}

export async function getContinuitySnapshot(): Promise<ContinuitySnapshot> {
  return invoke<ContinuitySnapshot>("get_continuity_snapshot");
}

export async function updateContinuitySettings(
  settings: ContinuitySettings,
): Promise<ContinuitySnapshot> {
  return invoke<ContinuitySnapshot>("update_continuity_settings", { settings });
}

export async function ringPhone(
  peerDeviceId: string | null = null,
  durationSec: number | null = null,
): Promise<ContinuitySnapshot> {
  return invoke<ContinuitySnapshot>("ring_phone", {
    peerDeviceId,
    durationSec,
  });
}

export async function stopPhoneRing(
  peerDeviceId: string | null = null,
): Promise<ContinuitySnapshot> {
  return invoke<ContinuitySnapshot>("stop_phone_ring", { peerDeviceId });
}

export async function copyOtpToClipboard(code: string): Promise<void> {
  return invoke<void>("copy_otp_to_clipboard", { code });
}

export async function clearMirroredNotifications(): Promise<ContinuitySnapshot> {
  return invoke<ContinuitySnapshot>("clear_mirrored_notifications");
}

export async function onContinuityStateChanged(
  handler: (snapshot: ContinuitySnapshot) => void,
): Promise<UnlistenFn> {
  return listen<ContinuitySnapshot>("continuity://state-changed", (event) => {
    handler(event.payload);
  });
}

// Phase 8: Direct PC <-> PC Mesh & Auto-Backup Rules

export type SyncRuleKind = "beamFolder" | "autoBackupInbox";

export interface MeshSyncRuleView {
  id: string;
  kind: SyncRuleKind;
  localDir: string;
  peerDeviceId: string;
  peerDeviceName: string;
  sourceLabel: string;
  enabled: boolean;
  wifiOnly: boolean;
  syncedFileCount: number;
  lastSyncAtMs?: number | null;
}

export type MeshActivityKind =
  | "paired"
  | "beamSent"
  | "backupSynced"
  | "backupSkipped"
  | "error";

export interface MeshActivityItem {
  id: string;
  kind: MeshActivityKind;
  title: string;
  detail: string;
  peerDeviceName: string;
  timestampMs: number;
}

export interface MeshPeerLinkView {
  deviceId: string;
  deviceName: string;
  platform: string;
  outboundMesh: boolean;
  status: PeerConnectionStatus;
  latencyMs?: number | null;
  macAddress?: string | null;
  lastKnownHost: string;
  activeRulesCount: number;
}

export interface MeshSnapshot {
  localDeviceName: string;
  peers: MeshPeerLinkView[];
  syncRules: MeshSyncRuleView[];
  activeRuleCount: number;
  activityLog: MeshActivityItem[];
}

export async function getMeshSnapshot(): Promise<MeshSnapshot> {
  return invoke<MeshSnapshot>("get_mesh_snapshot");
}

export async function pairPcManual(
  host: string,
  port: number,
  pin: string,
): Promise<MeshSnapshot> {
  return invoke<MeshSnapshot>("pair_pc_manual", { host, port, pin });
}

export async function pairPcQrUri(uri: string): Promise<MeshSnapshot> {
  return invoke<MeshSnapshot>("pair_pc_qr_uri", { uri });
}

export async function pickSyncRuleFolder(): Promise<string | null> {
  return invoke<string | null>("pick_sync_rule_folder");
}

export async function addSyncRule(
  kind: SyncRuleKind,
  localDir: string,
  peerDeviceId: string,
  sourceLabel: string | null = null,
): Promise<MeshSnapshot> {
  return invoke<MeshSnapshot>("add_sync_rule", {
    kind,
    localDir,
    peerDeviceId,
    sourceLabel,
  });
}

export async function toggleSyncRule(
  ruleId: string,
  enabled: boolean,
): Promise<MeshSnapshot> {
  return invoke<MeshSnapshot>("toggle_sync_rule", { ruleId, enabled });
}

export async function removeSyncRule(ruleId: string): Promise<MeshSnapshot> {
  return invoke<MeshSnapshot>("remove_sync_rule", { ruleId });
}

export async function triggerBeamFolderScan(): Promise<number> {
  return invoke<number>("trigger_beam_folder_scan");
}

export async function onMeshStateChanged(
  handler: (snapshot: MeshSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<MeshSnapshot>("mesh://state-changed", (event) => {
    handler(event.payload);
  });
}

// Phase 9: Zero-Copy File Browser & HTTP 206 Streaming

export interface PinnedMediaRoot {
  id: string;
  label: string;
  path: string;
  enabled: boolean;
  createdAtMs: number;
}

export interface ActiveStreamSession {
  sessionId: string;
  peerDeviceId: string;
  peerDeviceName: string;
  fileName: string;
  rootLabel: string;
  byteOffset: number;
  totalBytes: number;
  speedBytesPerSec: number;
  startedAtMs: number;
}

export interface StreamSnapshot {
  roots: PinnedMediaRoot[];
  activeSessions: ActiveStreamSession[];
}

export async function getStreamSnapshot(): Promise<StreamSnapshot> {
  return invoke<StreamSnapshot>("get_stream_snapshot");
}

export async function pickMediaRootFolder(): Promise<string | null> {
  return invoke<string | null>("pick_media_root_folder");
}

export async function addPinnedMediaRoot(
  path: string,
  label: string | null = null,
): Promise<StreamSnapshot> {
  return invoke<StreamSnapshot>("add_pinned_media_root", { path, label });
}

export async function togglePinnedMediaRoot(
  rootId: string,
  enabled: boolean,
): Promise<StreamSnapshot> {
  return invoke<StreamSnapshot>("toggle_pinned_media_root", {
    rootId,
    enabled,
  });
}

export async function removePinnedMediaRoot(
  rootId: string,
): Promise<StreamSnapshot> {
  return invoke<StreamSnapshot>("remove_pinned_media_root", { rootId });
}

export async function stopStreamSession(
  sessionId: string,
): Promise<StreamSnapshot> {
  return invoke<StreamSnapshot>("stop_stream_session", { sessionId });
}

export async function onStreamStateChanged(
  handler: (snapshot: StreamSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<StreamSnapshot>("stream://state-changed", (event) => {
    handler(event.payload);
  });
}

// Phase 10: Screen Peek, Screenshot Grab & LAN Mic/Cam (v2.0)

export interface DisplayInfo {
  id: string;
  name: string;
  width: number;
  height: number;
  isPrimary: boolean;
}

export interface CaptureSettings {
  allowScreenPeek: boolean;
  allowLanMic: boolean;
  allowLanCam: boolean;
  monitorMicLocally: boolean;
  allowPcAudioListen: boolean;
}

export interface ActiveAudioListenSession {
  sessionId: string;
  peerDeviceId: string;
  peerDeviceName: string;
  sampleRate: number;
  channels: number;
  startedAtMs: number;
}

export interface PcAudioListenStatus {
  active: boolean;
  listenerCount: number;
  sampleRate: number;
  channels: number;
  vuLevel: number;
  sessions: ActiveAudioListenSession[];
}

export interface ActivePeekSession {
  sessionId: string;
  peerDeviceId: string;
  peerDeviceName: string;
  displayId: string;
  fps: number;
  maxWidth: number;
  startedAtMs: number;
}

export interface LanMicStatus {
  active: boolean;
  peerDeviceId?: string | null;
  peerDeviceName?: string | null;
  transport: string;
  udpPort?: number | null;
  sampleRate: number;
  vuLevel: number;
  packetsReceived: number;
}

export interface LanCamStatus {
  active: boolean;
  peerDeviceId?: string | null;
  peerDeviceName?: string | null;
  width: number;
  height: number;
  fps: number;
  frameSeq: number;
  mjpegUrl?: string | null;
}

export interface CaptureSnapshot {
  settings: CaptureSettings;
  displays: DisplayInfo[];
  activePeeks: ActivePeekSession[];
  mic: LanMicStatus;
  cam: LanCamStatus;
  audioListen: PcAudioListenStatus;
}

export interface LatestCamFrameView {
  mimeType: string;
  base64Data: string;
  width: number;
  height: number;
  seq: number;
}

export async function getCaptureSnapshot(): Promise<CaptureSnapshot> {
  return invoke<CaptureSnapshot>("get_capture_snapshot");
}

export async function updateCaptureSettings(
  settings: CaptureSettings,
): Promise<CaptureSnapshot> {
  return invoke<CaptureSnapshot>("update_capture_settings", { settings });
}

export async function refreshCaptureDisplays(): Promise<CaptureSnapshot> {
  return invoke<CaptureSnapshot>("refresh_capture_displays");
}

export async function stopScreenPeek(
  sessionId: string,
): Promise<CaptureSnapshot> {
  return invoke<CaptureSnapshot>("stop_screen_peek", { sessionId });
}

export async function stopLanMic(): Promise<CaptureSnapshot> {
  return invoke<CaptureSnapshot>("stop_lan_mic");
}

export async function stopLanCam(): Promise<CaptureSnapshot> {
  return invoke<CaptureSnapshot>("stop_lan_cam");
}

export async function stopPcAudioListen(
  sessionId: string | null = null,
): Promise<CaptureSnapshot> {
  return invoke<CaptureSnapshot>("stop_pc_audio_listen", { sessionId });
}

export async function getLatestCamFrame(): Promise<LatestCamFrameView | null> {
  return invoke<LatestCamFrameView | null>("get_latest_cam_frame");
}

export async function onCaptureStateChanged(
  handler: (snapshot: CaptureSnapshot) => void,
): Promise<UnlistenFn> {
  return listen<CaptureSnapshot>("capture://state-changed", (event) => {
    handler(event.payload);
  });
}
