import {
  acceptIncomingOffer,
  addPinnedMediaRoot,
  addSyncRule,
  cancelPowerTimer,
  cancelTransfer,
  changeDownloadDirectory,
  clearClipboardHistory,
  clearCompletedTransfers,
  clearMirroredNotifications,
  closePairingSession,
  copyImageLocally,
  copyOtpToClipboard,
  copyTextLocally,
  declineIncomingOffer,
  deleteCustomMacro,
  executeMediaCommand,
  formatIpcError,
  getAppVersion,
  getCaptureSnapshot,
  getClipboardSnapshot,
  getContinuitySnapshot,
  getHubSnapshot,
  getHudSnapshot,
  getInputSnapshot,
  getLatestCamFrame,
  getMeshSnapshot,
  getRemoteSnapshot,
  getStreamSnapshot,
  getTransferSnapshot,
  onCaptureStateChanged,
  onClipboardStateChanged,
  onContinuityStateChanged,
  onHubStateChanged,
  onHudStateChanged,
  onInputStateChanged,
  onMeshStateChanged,
  onRemoteStateChanged,
  onStreamStateChanged,
  onTransferDragState,
  onTransferFilesDropped,
  onTransferStateChanged,
  openPairingSession,
  openTransferFile,
  openUrlLocally,
  pairPcManual,
  pairPcQrUri,
  pickAndSendFiles,
  pickAndSendFolder,
  pickMacroExecutable,
  pickMediaRootFolder,
  pickSyncRuleFolder,
  pullClipboard,
  pullClipboardImage,
  pushClipboard,
  pushClipboardImage,
  quitApp,
  readLocalClipboard,
  refreshDiscovery,
  refreshHud,
  refreshRemoteState,
  removePinnedMediaRoot,
  removeSyncRule,
  resetDefaultMacros,
  resumeTransfer,
  ringPhone,
  schedulePowerTimer,
  selectActiveTarget,
  sendFilePaths,
  sendUrl,
  setAutostartEnabled,
  setAutoSync,
  showTransferInFolder,
  stopLanCam,
  stopLanMic,
  stopPcAudioListen,
  stopPhoneRing,
  stopScreenPeek,
  stopStreamSession,
  switchAudioOutput,
  togglePinnedMediaRoot,
  toggleSyncRule,
  triggerBeamFolderScan,
  triggerCustomMacro,
  triggerMovieHotkey,
  unpairDevice,
  updateCaptureSettings,
  updateContinuitySettings,
  upsertCustomMacro,
  wakeDevice,
} from "./ipc/tauri_bridge";
import { ClipboardView } from "./views/clipboard/clipboard_view";
import { ContinuityCard } from "./views/hud/continuity_card";
import { HudView } from "./views/hud/hud_view";
import { MeshView } from "./views/mesh/mesh_view";
import { HubView } from "./views/pairing/hub_view";
import { InputPanel } from "./views/remote/input_panel";
import { RemoteView } from "./views/remote/remote_view";
import { TransferView } from "./views/transfer/transfer_view";

async function bootstrap(): Promise<void> {
  const root = document.getElementById("app");
  if (!root) return;

  const view = new HubView(root, {
    onOpenPairing: () => {
      void openPairingSession().catch((err) => {
        view.showToast(formatIpcError(err), true);
      });
    },
    onClosePairing: () => {
      void closePairingSession().catch((err) => {
        view.showToast(formatIpcError(err), true);
      });
    },
    onRegeneratePairing: () => {
      void openPairingSession().catch((err) => {
        view.showToast(formatIpcError(err), true);
      });
    },
    onScanLan: () => {
      void refreshDiscovery()
        .then(() => view.showToast("LAN discovery beacon broadcast sent."))
        .catch((err) => view.showToast(formatIpcError(err), true));
    },
    onUnpairDevice: (deviceId: string) => {
      view.setBusyDevice(deviceId);
      void unpairDevice(deviceId)
        .then(() => view.showToast("Device unpaired and revoked."))
        .catch((err) => view.showToast(formatIpcError(err), true))
        .finally(() => view.setBusyDevice(null));
    },
    onSelectActiveTarget: (deviceId: string) => {
      void selectActiveTarget(deviceId).catch((err) => {
        view.showToast(formatIpcError(err), true);
      });
    },
    onToggleAutostart: (enabled: boolean) => {
      void setAutostartEnabled(enabled)
        .then((actual) => {
          view.showToast(
            actual
              ? "Auto-Start enabled (launches minimized to tray)."
              : "Auto-Start disabled.",
          );
        })
        .catch((err) => view.showToast(formatIpcError(err), true));
    },
    onQuit: () => {
      void quitApp().catch((err) => {
        view.showToast(formatIpcError(err), true);
      });
    },
    onUpcomingMode: (label: string) => {
      view.showToast(`${label} view arrives in the next Rust phase.`);
    },
    onRetry: () => {
      void loadInitialSnapshot(
        view,
        clipboardView,
        transferView,
        remoteView,
        inputPanel,
        hudView,
        continuityCard,
        meshView,
      );
    },
  });

  void getAppVersion().then((v) => view.setAppVersion(v));

  const clipboardView = new ClipboardView({
    onPasteLocal: async () => {
      try {
        return await readLocalClipboard();
      } catch (err) {
        view.showToast(formatIpcError(err), true);
        return null;
      }
    },
    onPushClipboard: async (text, target) => {
      try {
        await pushClipboard(text, target);
        view.showToast("Clipboard beamed over TLS 1.3.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onPullClipboard: async (peerDeviceId) => {
      try {
        const item = await pullClipboard(peerDeviceId);
        view.showToast(`Pulled clipboard from ${item.peerDeviceName}.`);
        return item;
      } catch (err) {
        view.showToast(formatIpcError(err), true);
        return null;
      }
    },
    onPushClipboardImage: async (target) => {
      try {
        await pushClipboardImage(target);
        view.showToast("Clipboard PNG beamed over TLS 1.3.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onPullClipboardImage: async (peerDeviceId) => {
      try {
        const item = await pullClipboardImage(peerDeviceId);
        view.showToast(`Pulled image from ${item.peerDeviceName}.`);
        return item;
      } catch (err) {
        view.showToast(formatIpcError(err), true);
        return null;
      }
    },
    onCopyImageLocally: async (imageId) => {
      try {
        await copyImageLocally(imageId);
        view.showToast("Image copied to Windows clipboard.");
        return true;
      } catch (err) {
        view.showToast(formatIpcError(err), true);
        return false;
      }
    },
    onSendUrl: async (url, target) => {
      try {
        await sendUrl(url, target);
        view.showToast("URL sent to phone browser.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onOpenUrlLocally: async (url) => {
      try {
        await openUrlLocally(url);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onCopyLocally: async (text) => {
      try {
        await copyTextLocally(text);
        view.showToast("Copied to Windows clipboard.");
        return true;
      } catch (err) {
        view.showToast(formatIpcError(err), true);
        return false;
      }
    },
    onSetAutoSync: async (peerDeviceId, enabled) => {
      try {
        await setAutoSync(peerDeviceId, enabled);
        view.showToast(
          enabled
            ? "Auto-Sync enabled for this device."
            : "Auto-Sync disabled for this device.",
        );
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onClearHistory: async () => {
      try {
        await clearClipboardHistory();
        view.showToast("Session clipboard history cleared.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
  });

  const transferView = new TransferView({
    onSendFiles: async (target) => {
      try {
        const count = await pickAndSendFiles(target);
        if (count > 0) {
          view.showToast(
            `Offered ${count} file${count === 1 ? "" : "s"} for transfer.`,
          );
        }
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onSendFolder: async (target) => {
      try {
        const count = await pickAndSendFolder(target);
        if (count > 0) {
          view.showToast(
            `Offered ${count} file${count === 1 ? "" : "s"} from folder.`,
          );
        }
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onAcceptOffer: async (batchId) => {
      try {
        await acceptIncomingOffer(batchId);
        view.showToast("Accepted incoming transfer.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onDeclineOffer: async (batchId) => {
      try {
        await declineIncomingOffer(batchId);
        view.showToast("Declined incoming transfer.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onCancelTransfer: async (transferId) => {
      try {
        await cancelTransfer(transferId);
        view.showToast("Transfer cancelled.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onResumeTransfer: async (transferId) => {
      try {
        await resumeTransfer(transferId);
        view.showToast("Resuming transfer…");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onChangeFolder: async () => {
      try {
        await changeDownloadDirectory();
        view.showToast("Download folder updated.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onOpenFile: async (transferId) => {
      try {
        await openTransferFile(transferId);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onShowInFolder: async (transferId) => {
      try {
        await showTransferInFolder(transferId);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onClearCompleted: async () => {
      try {
        await clearCompletedTransfers();
        view.showToast("Cleared completed transfers.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
  });

  const remoteView = new RemoteView({
    onMediaCommand: async (action, volumePercent) => {
      try {
        await executeMediaCommand(action, volumePercent ?? null);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onSchedulePower: async (mode, durationSec) => {
      try {
        await schedulePowerTimer(mode, durationSec);
        view.showToast(
          mode === "shutdown"
            ? "Shutdown countdown armed."
            : "Sleep countdown armed.",
        );
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onCancelPower: async () => {
      try {
        await cancelPowerTimer();
        view.showToast("Power timer cancelled.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onRefreshState: async () => {
      try {
        await refreshRemoteState();
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
  });

  const inputPanel = new InputPanel({
    onTriggerHotkey: async (hotkey) => {
      try {
        await triggerMovieHotkey(hotkey);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onTriggerMacro: async (macroId) => {
      try {
        await triggerCustomMacro(macroId);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onUpsertMacro: async (macroDef) => {
      try {
        await upsertCustomMacro(macroDef);
        view.showToast(`Saved macro "${macroDef.label}".`);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onDeleteMacro: async (macroId) => {
      try {
        await deleteCustomMacro(macroId);
        view.showToast("Macro removed.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onResetDefaultMacros: async () => {
      try {
        await resetDefaultMacros();
        view.showToast("Starter macros restored.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onPickMacroExecutable: async () => {
      try {
        return await pickMacroExecutable();
      } catch (err) {
        view.showToast(formatIpcError(err), true);
        return null;
      }
    },
  });

  const hudView = new HudView({
    onRefresh: async () => {
      try {
        await refreshHud();
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onSwitchAudio: async (endpointId, endpointName) => {
      try {
        await switchAudioOutput(endpointId);
        view.showToast(`Switched audio to ${endpointName}.`);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onWakeDevice: async (deviceName, macAddress, lastKnownHost) => {
      try {
        await wakeDevice(macAddress, lastKnownHost);
        view.showToast(`Magic packet sent to ${deviceName}.`);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
  });

  const continuityCard = new ContinuityCard({
    onUpdateSettings: async (settings) => {
      try {
        await updateContinuitySettings(settings);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onRingPhone: async () => {
      try {
        await ringPhone();
        view.showToast("Ringing your phone…");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onStopRing: async () => {
      try {
        await stopPhoneRing();
        view.showToast("Stopped ringing.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onCopyOtp: async (rawCode, formattedCode) => {
      try {
        await copyOtpToClipboard(rawCode);
        view.showToast(`OTP ${formattedCode} copied.`);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onClearNotifications: async () => {
      try {
        await clearMirroredNotifications();
        view.showToast("Mirrored notifications cleared.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
  });

  const meshView = new MeshView({
    onPairManual: async (host, port, pin) => {
      try {
        await pairPcManual(host, port, pin);
        view.showToast("PC paired over pinned TLS 1.3.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onPairQrUri: async (uri) => {
      try {
        await pairPcQrUri(uri);
        view.showToast("PC paired from URI.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onPickFolder: async () => {
      try {
        return await pickSyncRuleFolder();
      } catch (err) {
        view.showToast(formatIpcError(err), true);
        return null;
      }
    },
    onAddRule: async (kind, localDir, peerDeviceId, sourceLabel) => {
      try {
        await addSyncRule(kind, localDir, peerDeviceId, sourceLabel);
        view.showToast("Sync rule added.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onToggleRule: async (ruleId, enabled) => {
      try {
        await toggleSyncRule(ruleId, enabled);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onRemoveRule: async (ruleId) => {
      try {
        await removeSyncRule(ruleId);
        view.showToast("Sync rule removed.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onScanNow: async () => {
      try {
        const count = await triggerBeamFolderScan();
        view.showToast(
          count > 0
            ? `Auto-beamed ${count} file${count === 1 ? "" : "s"}.`
            : "Beam folders are up to date.",
        );
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onWakePeer: async (deviceName, macAddress, lastKnownHost) => {
      try {
        await wakeDevice(macAddress, lastKnownHost);
        view.showToast(`Magic packet sent to ${deviceName}.`);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onPinMediaFolder: async () => {
      try {
        const folder = await pickMediaRootFolder();
        if (!folder) return;
        await addPinnedMediaRoot(folder);
        view.showToast("Pinned folder for HTTP 206 streaming.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onToggleMediaRoot: async (rootId, enabled) => {
      try {
        await togglePinnedMediaRoot(rootId, enabled);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onRemoveMediaRoot: async (rootId) => {
      try {
        await removePinnedMediaRoot(rootId);
        view.showToast("Media folder unpinned.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onStopStream: async (sessionId) => {
      try {
        await stopStreamSession(sessionId);
        view.showToast("Stream session stopped.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onUpdateCaptureSettings: async (settings) => {
      try {
        await updateCaptureSettings(settings);
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onStopPeek: async (sessionId) => {
      try {
        await stopScreenPeek(sessionId);
        view.showToast("Screen Peek stopped.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onStopMic: async () => {
      try {
        await stopLanMic();
        view.showToast("LAN Mic stopped.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onStopCam: async () => {
      try {
        await stopLanCam();
        view.showToast("LAN Cam stopped.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onStopPcAudioListen: async (sessionId) => {
      try {
        await stopPcAudioListen(sessionId ?? null);
        view.showToast("Private Listening stopped.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
    onGetLatestCamFrame: async () => {
      try {
        return await getLatestCamFrame();
      } catch {
        return null;
      }
    },
    onCopyMjpegUrl: async (url) => {
      try {
        await copyTextLocally(url);
        view.showToast("Local OBS MJPEG URL copied.");
      } catch (err) {
        view.showToast(formatIpcError(err), true);
      }
    },
  });

  hudView.setContinuityElement(continuityCard.element);
  remoteView.setInputElement(inputPanel.element);
  remoteView.setHudElement(hudView.element);

  view.setClipboardElement(clipboardView.element);
  view.setTransferElement(transferView.element);
  view.setRemoteElement(remoteView.element);
  view.setMeshElement(meshView.element);

  await onHubStateChanged((snapshot) => {
    view.setSnapshot(snapshot);
    clipboardView.setHubContext(
      snapshot.peerSessions,
      snapshot.activeTargetDeviceId,
      snapshot.localInfo?.deviceName ?? "This PC",
    );
    transferView.setHubContext(
      snapshot.peerSessions,
      snapshot.activeTargetDeviceId,
    );
    remoteView.setLocalDeviceName(snapshot.localInfo?.deviceName ?? "This PC");
    const onlineCount = snapshot.peerSessions.filter(
      (p) => p.status === "connected",
    ).length;
    inputPanel.setOnlineCount(onlineCount);
    hudView.setPeers(snapshot.peerSessions);
    continuityCard.setHasOnlinePeer(onlineCount > 0);
    meshView.setDiscoveredPeers(snapshot.discoveredPeers);
  });

  await onClipboardStateChanged((clipSnap) => {
    clipboardView.setSnapshot(clipSnap);
  });

  await onTransferStateChanged((xferSnap) => {
    transferView.setSnapshot(xferSnap);
  });

  await onRemoteStateChanged((remoteSnap) => {
    remoteView.setSnapshot(remoteSnap);
  });

  await onInputStateChanged((inputSnap) => {
    inputPanel.setSnapshot(inputSnap);
  });

  await onHudStateChanged((hudSnap) => {
    hudView.setSnapshot(hudSnap);
  });

  await onContinuityStateChanged((contSnap) => {
    continuityCard.setSnapshot(contSnap);
  });

  await onMeshStateChanged((meshSnap) => {
    meshView.setSnapshot(meshSnap);
  });

  await onStreamStateChanged((streamSnap) => {
    meshView.setStreamSnapshot(streamSnap);
  });

  await onCaptureStateChanged((captureSnap) => {
    meshView.setCaptureSnapshot(captureSnap);
  });

  await onTransferDragState((isDragging) => {
    transferView.setDragging(isDragging);
    if (isDragging) {
      view.setMode("drop");
    }
  });

  await onTransferFilesDropped((paths) => {
    view.setMode("drop");
    void sendFilePaths(paths, transferView.currentTarget())
      .then((count) => {
        view.showToast(
          `Offered ${count} dropped file${count === 1 ? "" : "s"}.`,
        );
      })
      .catch((err) => {
        view.showToast(formatIpcError(err), true);
      });
  });

  await loadInitialSnapshot(
    view,
    clipboardView,
    transferView,
    remoteView,
    inputPanel,
    hudView,
    continuityCard,
    meshView,
  );
}

async function loadInitialSnapshot(
  view: HubView,
  clipboardView: ClipboardView,
  transferView: TransferView,
  remoteView: RemoteView,
  inputPanel: InputPanel,
  hudView: HudView,
  continuityCard: ContinuityCard,
  meshView: MeshView,
): Promise<void> {
  view.setLoading(true);
  try {
    const [
      hubSnap,
      clipSnap,
      xferSnap,
      remoteSnap,
      inputSnap,
      hudSnap,
      contSnap,
      meshSnap,
      streamSnap,
      captureSnap,
    ] = await Promise.all([
      getHubSnapshot(),
      getClipboardSnapshot(),
      getTransferSnapshot(),
      getRemoteSnapshot(),
      getInputSnapshot(),
      getHudSnapshot(),
      getContinuitySnapshot(),
      getMeshSnapshot(),
      getStreamSnapshot(),
      getCaptureSnapshot(),
    ]);
    view.setSnapshot(hubSnap);
    clipboardView.setHubContext(
      hubSnap.peerSessions,
      hubSnap.activeTargetDeviceId,
      hubSnap.localInfo?.deviceName ?? "This PC",
    );
    clipboardView.setSnapshot(clipSnap);
    transferView.setHubContext(
      hubSnap.peerSessions,
      hubSnap.activeTargetDeviceId,
    );
    transferView.setSnapshot(xferSnap);
    remoteView.setLocalDeviceName(hubSnap.localInfo?.deviceName ?? "This PC");
    remoteView.setSnapshot(remoteSnap);
    const onlineCount = hubSnap.peerSessions.filter(
      (p) => p.status === "connected",
    ).length;
    inputPanel.setOnlineCount(onlineCount);
    inputPanel.setSnapshot(inputSnap);
    hudView.setPeers(hubSnap.peerSessions);
    hudView.setSnapshot(hudSnap);
    continuityCard.setHasOnlinePeer(onlineCount > 0);
    continuityCard.setSnapshot(contSnap);
    meshView.setDiscoveredPeers(hubSnap.discoveredPeers);
    meshView.setSnapshot(meshSnap);
    meshView.setStreamSnapshot(streamSnap);
    meshView.setCaptureSnapshot(captureSnap);
  } catch (err) {
    view.setError(formatIpcError(err));
  }
}

void bootstrap();
