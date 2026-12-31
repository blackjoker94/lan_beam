import type {
  BeamTarget,
  IncomingTransferOffer,
  PeerSessionView,
  TransferItem,
  TransferSnapshot,
} from "../../ipc/tauri_bridge";

export interface TransferViewCallbacks {
  onSendFiles: (target: BeamTarget) => Promise<void>;
  onSendFolder: (target: BeamTarget) => Promise<void>;
  onAcceptOffer: (batchId: string) => Promise<void>;
  onDeclineOffer: (batchId: string) => Promise<void>;
  onCancelTransfer: (transferId: string) => Promise<void>;
  onResumeTransfer: (transferId: string) => Promise<void>;
  onChangeFolder: () => Promise<void>;
  onOpenFile: (transferId: string) => Promise<void>;
  onShowInFolder: (transferId: string) => Promise<void>;
  onClearCompleted: () => Promise<void>;
}

function el<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  className?: string,
  text?: string,
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let value = bytes;
  let unitIdx = 0;
  while (value >= 1024 && unitIdx < units.length - 1) {
    value /= 1024;
    unitIdx += 1;
  }
  const decimals = unitIdx === 0 || value >= 100 ? 0 : value >= 10 ? 1 : 2;
  return `${value.toFixed(decimals)} ${units[unitIdx]}`;
}

function formatSpeed(bytesPerSec: number): string {
  if (!Number.isFinite(bytesPerSec) || bytesPerSec <= 1) return "0 B/s";
  return `${formatBytes(bytesPerSec)}/s`;
}

function formatEta(etaSeconds: number | null): string {
  if (etaSeconds === null || !Number.isFinite(etaSeconds) || etaSeconds <= 0) {
    return "—";
  }
  if (etaSeconds < 60) return `${Math.ceil(etaSeconds)}s`;
  const mins = Math.floor(etaSeconds / 60);
  const secs = Math.floor(etaSeconds % 60);
  return `${mins}m ${String(secs).padStart(2, "0")}s`;
}

function statusLabel(status: TransferItem["status"]): string {
  switch (status) {
    case "queued":
      return "Queued";
    case "awaitingAccept":
      return "Awaiting Accept";
    case "transferring":
      return "Streaming";
    case "paused":
      return "Paused";
    case "completed":
      return "Completed";
    case "cancelled":
      return "Cancelled";
    case "failed":
      return "Failed";
  }
}

function statusClass(status: TransferItem["status"]): string {
  switch (status) {
    case "completed":
      return "success";
    case "transferring":
      return "beacon";
    case "queued":
    case "awaitingAccept":
    case "paused":
      return "warning";
    case "failed":
    case "cancelled":
      return "danger";
  }
}

/**
 * Optical Glass v5 High-Speed Streaming File / Photo / APK Drop view.
 * Strictly zero `innerHTML`: all untrusted peer filenames render via `textContent`.
 */
export class TransferView {
  readonly element: HTMLElement;
  private readonly cb: TransferViewCallbacks;

  private readonly targetRow: HTMLDivElement;
  private readonly dropZone: HTMLDivElement;
  private readonly dropSubtitle: HTMLParagraphElement;
  private readonly sendFilesBtn: HTMLButtonElement;
  private readonly sendFolderBtn: HTMLButtonElement;
  private readonly activeCountText: HTMLSpanElement;
  private readonly speedText: HTMLSpanElement;
  private readonly offersContainer: HTMLDivElement;
  private readonly queueContainer: HTMLDivElement;
  private readonly clearBtn: HTMLButtonElement;
  private readonly folderPathText: HTMLSpanElement;

  private peers: PeerSessionView[] = [];
  private activeTargetId: string | null = null;
  private targetMode: "active" | "allOnline" = "active";
  private isDragging = false;
  private snapshot: TransferSnapshot = {
    downloadDirectory: "",
    pendingOffers: [],
    items: [],
    activeCount: 0,
    totalSpeedBytesPerSec: 0,
  };

  constructor(callbacks: TransferViewCallbacks) {
    this.cb = callbacks;

    this.element = el("section", "drop-view");

    // 5fr / 7fr spatial split
    const grid = el("div", "drop-grid");

    // Left panel: target chips, dashed drop zone, telemetry strip
    const leftPanel = el("div", "drop-panel glass-panel");
    const leftHeader = el("div", "drop-panel-header");
    leftHeader.appendChild(el("h2", "drop-title", "File Drop"));
    leftHeader.appendChild(
      el("span", "status-pill muted mono", "TLS 1.3 · Zero-RAM"),
    );
    leftPanel.appendChild(leftHeader);

    this.targetRow = el("div", "drop-target-row");
    leftPanel.appendChild(this.targetRow);

    this.dropZone = el("div", "drop-zone");
    const dzIcon = el("div", "drop-zone-icon", "⇪");
    this.dropZone.appendChild(dzIcon);
    this.dropZone.appendChild(
      el("h3", "drop-zone-title", "Drop files or folders here"),
    );
    this.dropSubtitle = el(
      "p",
      "drop-zone-sub",
      "Direct LAN streaming with atomic .part writes and SHA-256 verification.",
    );
    this.dropZone.appendChild(this.dropSubtitle);

    const actions = el("div", "drop-zone-actions");
    this.sendFilesBtn = el("button", "btn btn-pearl", "Send Files");
    this.sendFilesBtn.type = "button";
    this.sendFilesBtn.addEventListener("click", () => {
      void this.cb.onSendFiles(this.currentTarget());
    });
    this.sendFolderBtn = el("button", "btn", "Send Folder");
    this.sendFolderBtn.type = "button";
    this.sendFolderBtn.addEventListener("click", () => {
      void this.cb.onSendFolder(this.currentTarget());
    });
    actions.appendChild(this.sendFilesBtn);
    actions.appendChild(this.sendFolderBtn);
    this.dropZone.appendChild(actions);
    leftPanel.appendChild(this.dropZone);

    // Telemetry strip
    const telemetry = el("div", "drop-telemetry");
    const activeCell = el("div", "drop-stat");
    activeCell.appendChild(el("span", "drop-stat-label", "Active Streams"));
    this.activeCountText = el("span", "drop-stat-value mono", "0");
    activeCell.appendChild(this.activeCountText);
    const speedCell = el("div", "drop-stat");
    speedCell.appendChild(el("span", "drop-stat-label", "Aggregate Speed"));
    this.speedText = el("span", "drop-stat-value mono", "0 B/s");
    speedCell.appendChild(this.speedText);
    telemetry.appendChild(activeCell);
    telemetry.appendChild(speedCell);
    leftPanel.appendChild(telemetry);

    grid.appendChild(leftPanel);

    // Right panel: incoming offers + transfer queue
    const rightPanel = el("div", "drop-panel glass-panel");
    const rightHeader = el("div", "drop-panel-header");
    rightHeader.appendChild(el("h2", "drop-title", "Transfers"));
    this.clearBtn = el("button", "btn btn-sm", "Clear Completed");
    this.clearBtn.type = "button";
    this.clearBtn.addEventListener("click", () => {
      void this.cb.onClearCompleted();
    });
    rightHeader.appendChild(this.clearBtn);
    rightPanel.appendChild(rightHeader);

    this.offersContainer = el("div", "drop-offers-list");
    rightPanel.appendChild(this.offersContainer);

    this.queueContainer = el("div", "drop-queue-list");
    rightPanel.appendChild(this.queueContainer);

    grid.appendChild(rightPanel);
    this.element.appendChild(grid);

    // Persistent Save-To footer
    const footer = el("div", "drop-footer glass-panel");
    const pathGroup = el("div", "drop-footer-path");
    pathGroup.appendChild(el("span", "drop-footer-label", "Save to:"));
    this.folderPathText = el("span", "drop-footer-dir mono", "Downloads\\LanBeam");
    pathGroup.appendChild(this.folderPathText);
    footer.appendChild(pathGroup);

    const changeFolderBtn = el("button", "btn btn-sm", "Change Folder");
    changeFolderBtn.type = "button";
    changeFolderBtn.addEventListener("click", () => {
      void this.cb.onChangeFolder();
    });
    footer.appendChild(changeFolderBtn);

    this.element.appendChild(footer);
    this.render();
  }

  currentTarget(): BeamTarget {
    if (this.targetMode === "allOnline") {
      return { type: "allOnline" };
    }
    return { type: "active", deviceId: this.activeTargetId };
  }

  setHubContext(
    peers: PeerSessionView[],
    activeTargetDeviceId: string | null,
  ): void {
    this.peers = peers;
    this.activeTargetId = activeTargetDeviceId;
    this.renderTargets();
    this.syncSendAvailability();
  }

  setSnapshot(snapshot: TransferSnapshot): void {
    this.snapshot = snapshot;
    this.render();
  }

  setDragging(isDragging: boolean): void {
    this.isDragging = isDragging;
    this.dropZone.classList.toggle("dragging", isDragging);
    this.dropSubtitle.textContent = isDragging
      ? "Release to beam these files over TLS 1.3."
      : "Direct LAN streaming with atomic .part writes and SHA-256 verification.";
  }

  private render(): void {
    this.renderTargets();
    this.syncSendAvailability();

    this.activeCountText.textContent = String(this.snapshot.activeCount);
    this.speedText.textContent = formatSpeed(
      this.snapshot.totalSpeedBytesPerSec,
    );
    this.folderPathText.textContent =
      this.snapshot.downloadDirectory || "Downloads\\LanBeam";
    this.folderPathText.title = this.snapshot.downloadDirectory;

    this.renderOffers(this.snapshot.pendingOffers);
    this.renderQueue(this.snapshot.items);

    const hasTerminal = this.snapshot.items.some(
      (i) =>
        i.status === "completed" ||
        i.status === "cancelled" ||
        i.status === "failed",
    );
    this.clearBtn.disabled = !hasTerminal;
  }

  private renderTargets(): void {
    const online = this.peers.filter((p) => p.status === "connected");
    const activePeer =
      online.find((p) => p.device.deviceId === this.activeTargetId) ??
      online[0] ??
      null;

    const nodes: HTMLElement[] = [];
    const activeLabel = activePeer
      ? activePeer.device.deviceName
      : "No Online Device";
    const activeChip = el(
      "button",
      `drop-target-chip${this.targetMode === "active" ? " active" : ""}`,
      activeLabel,
    );
    activeChip.type = "button";
    activeChip.addEventListener("click", () => {
      this.targetMode = "active";
      this.renderTargets();
      this.syncSendAvailability();
    });
    nodes.push(activeChip);

    const allChip = el(
      "button",
      `drop-target-chip${this.targetMode === "allOnline" ? " active" : ""}`,
      `All Online (${online.length})`,
    );
    allChip.type = "button";
    allChip.addEventListener("click", () => {
      this.targetMode = "allOnline";
      this.renderTargets();
      this.syncSendAvailability();
    });
    nodes.push(allChip);

    this.targetRow.replaceChildren(...nodes);
  }

  private syncSendAvailability(): void {
    const hasOnline = this.peers.some((p) => p.status === "connected");
    this.sendFilesBtn.disabled = !hasOnline;
    this.sendFolderBtn.disabled = !hasOnline;
    this.dropZone.classList.toggle("offline", !hasOnline && !this.isDragging);
  }

  private renderOffers(offers: IncomingTransferOffer[]): void {
    if (offers.length === 0) {
      this.offersContainer.style.display = "none";
      this.offersContainer.replaceChildren();
      return;
    }
    this.offersContainer.style.display = "flex";
    const cards = offers.map((offer) => {
      const card = el("div", "drop-offer-card");
      const top = el("div", "drop-offer-top");
      top.appendChild(
        el("span", "drop-offer-title", `Incoming from ${offer.peerDeviceName}`),
      );
      top.appendChild(
        el(
          "span",
          "status-pill beacon mono",
          `${offer.files.length} file${offer.files.length === 1 ? "" : "s"} · ${formatBytes(offer.totalBytes)}`,
        ),
      );
      card.appendChild(top);

      const previewNames = offer.files
        .slice(0, 3)
        .map((f) => f.fileName)
        .join(", ");
      const extra =
        offer.files.length > 3 ? ` +${offer.files.length - 3} more` : "";
      card.appendChild(
        el("p", "drop-offer-files mono", `${previewNames}${extra}`),
      );

      const actions = el("div", "drop-offer-actions");
      const declineBtn = el("button", "btn btn-sm btn-ghost-danger", "Decline");
      declineBtn.type = "button";
      declineBtn.addEventListener("click", () => {
        void this.cb.onDeclineOffer(offer.batchId);
      });
      const acceptBtn = el("button", "btn btn-sm btn-pearl", "Accept & Save");
      acceptBtn.type = "button";
      acceptBtn.addEventListener("click", () => {
        void this.cb.onAcceptOffer(offer.batchId);
      });
      actions.appendChild(declineBtn);
      actions.appendChild(acceptBtn);
      card.appendChild(actions);
      return card;
    });
    this.offersContainer.replaceChildren(...cards);
  }

  private renderQueue(items: TransferItem[]): void {
    if (items.length === 0) {
      const empty = el(
        "div",
        "drop-empty",
        "No transfers yet.\nDrag & drop files on the left or send from your phone.",
      );
      this.queueContainer.replaceChildren(empty);
      return;
    }

    const cards = items.map((item) => {
      const card = el("div", "drop-item-card");
      const top = el("div", "drop-item-top");
      const arrow = item.direction === "incoming" ? "↓" : "↑";
      top.appendChild(el("span", "drop-dir-badge mono", arrow));
      top.appendChild(el("span", "drop-item-name", item.fileName));
      top.appendChild(
        el(
          "span",
          `status-pill ${statusClass(item.status)}`,
          statusLabel(item.status),
        ),
      );
      card.appendChild(top);

      if (item.relativePath && item.relativePath.length > 0) {
        card.appendChild(
          el("span", "drop-relpath-chip mono", item.relativePath),
        );
      }

      const pct =
        item.totalBytes > 0
          ? Math.min(100, (item.bytesTransferred / item.totalBytes) * 100)
          : item.status === "completed"
            ? 100
            : 0;
      const track = el("div", "drop-progress-track");
      const fill = el(
        "div",
        `drop-progress-fill ${statusClass(item.status)}`,
      );
      fill.style.width = `${pct.toFixed(1)}%`;
      track.appendChild(fill);
      card.appendChild(track);

      const meta = el("div", "drop-item-meta mono");
      const sizeText = `${formatBytes(item.bytesTransferred)} / ${formatBytes(item.totalBytes)}`;
      const peerText = `${item.direction === "incoming" ? "from" : "to"} ${item.peerDeviceName}`;
      meta.appendChild(el("span", undefined, `${sizeText} · ${peerText}`));
      if (item.status === "transferring") {
        meta.appendChild(
          el(
            "span",
            undefined,
            `${formatSpeed(item.speedBytesPerSec)} · ETA ${formatEta(item.etaSeconds)}`,
          ),
        );
      } else if (item.sha256) {
        meta.appendChild(el("span", undefined, `SHA-256 ${item.sha256.slice(0, 8)}`));
      } else if (item.errorMessage) {
        meta.appendChild(el("span", "drop-error-text", item.errorMessage));
      }
      card.appendChild(meta);

      const actions = el("div", "drop-item-actions");
      if (
        item.status === "queued" ||
        item.status === "awaitingAccept" ||
        item.status === "transferring"
      ) {
        const cancelBtn = el("button", "btn btn-sm btn-ghost-danger", "Cancel");
        cancelBtn.type = "button";
        cancelBtn.addEventListener("click", () => {
          void this.cb.onCancelTransfer(item.transferId);
        });
        actions.appendChild(cancelBtn);
      }
      if (item.status === "paused") {
        if (item.resumable) {
          const resumeBtn = el("button", "btn btn-sm btn-pearl", "Resume");
          resumeBtn.type = "button";
          resumeBtn.addEventListener("click", () => {
            void this.cb.onResumeTransfer(item.transferId);
          });
          actions.appendChild(resumeBtn);
        }
        const cancelBtn = el("button", "btn btn-sm btn-ghost-danger", "Cancel");
        cancelBtn.type = "button";
        cancelBtn.addEventListener("click", () => {
          void this.cb.onCancelTransfer(item.transferId);
        });
        actions.appendChild(cancelBtn);
      }
      if (item.status === "completed" && item.savedPath) {
        const openBtn = el("button", "btn btn-sm", "Open");
        openBtn.type = "button";
        openBtn.addEventListener("click", () => {
          void this.cb.onOpenFile(item.transferId);
        });
        const folderBtn = el("button", "btn btn-sm", "Show in Folder");
        folderBtn.type = "button";
        folderBtn.addEventListener("click", () => {
          void this.cb.onShowInFolder(item.transferId);
        });
        actions.appendChild(openBtn);
        actions.appendChild(folderBtn);
      }
      if (actions.childNodes.length > 0) {
        card.appendChild(actions);
      }

      return card;
    });

    this.queueContainer.replaceChildren(...cards);
  }
}
