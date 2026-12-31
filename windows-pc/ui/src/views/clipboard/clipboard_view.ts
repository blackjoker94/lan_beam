import type {
  BeamTarget,
  ClipboardBeamItem,
  ClipboardSnapshot,
  PeerSessionView,
} from "../../ipc/tauri_bridge";

export interface ClipboardViewCallbacks {
  onPasteLocal: () => Promise<string | null>;
  onPushClipboard: (text: string, target: BeamTarget) => Promise<void>;
  onPullClipboard: (peerDeviceId: string | null) => Promise<ClipboardBeamItem | null>;
  onPushClipboardImage: (target: BeamTarget) => Promise<void>;
  onPullClipboardImage: (peerDeviceId: string | null) => Promise<ClipboardBeamItem | null>;
  onCopyImageLocally: (imageId: string) => Promise<boolean>;
  onSendUrl: (url: string, target: BeamTarget) => Promise<void>;
  onOpenUrlLocally: (url: string) => Promise<void>;
  onCopyLocally: (text: string) => Promise<boolean>;
  onSetAutoSync: (peerDeviceId: string, enabled: boolean) => Promise<void>;
  onClearHistory: () => Promise<void>;
}

type HistoryFilter = "all" | "incoming" | "links" | "images";

function formatImageSize(bytes: number | null | undefined): string {
  if (!bytes || !Number.isFinite(bytes) || bytes <= 0) return "";
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  if (bytes >= 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${bytes} B`;
}

const MAX_WS_BYTES = 65536;
const textEncoder = new TextEncoder();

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

function formatRelativeTime(timestampMs: number): string {
  const diffSec = Math.max(0, Math.floor((Date.now() - timestampMs) / 1000));
  if (diffSec < 5) return "Just now";
  if (diffSec < 60) return `${diffSec}s ago`;
  const diffMin = Math.floor(diffSec / 60);
  if (diffMin < 60) return `${diffMin}m ago`;
  const diffHr = Math.floor(diffMin / 60);
  if (diffHr < 24) return `${diffHr}h ago`;
  return `${Math.floor(diffHr / 24)}d ago`;
}

/**
 * Windows Hub Phase 2 — Clipboard Beam & Quick URL Links view.
 * Strictly zero business logic and zero `innerHTML` sinks.
 */
export class ClipboardView {
  private readonly container: HTMLElement;
  private readonly cb: ClipboardViewCallbacks;

  private sessions: PeerSessionView[] = [];
  private activeTargetId: string | null = null;
  private localDeviceName = "This PC";
  private snapshot: ClipboardSnapshot = { history: [], autoSyncPeerIds: [] };

  private broadcastToAll = false;
  private selectedPeerOverride: string | null = null;
  private historyFilter: HistoryFilter = "all";
  private bufferText = "";
  private urlDraft = "";
  private copiedItemId: string | null = null;
  private copiedTimer: number | null = null;
  private isBeaming = false;
  private isPulling = false;

  private composerTextarea: HTMLTextAreaElement | null = null;
  private byteCounterEl: HTMLSpanElement | null = null;
  private beamButtonEl: HTMLButtonElement | null = null;

  constructor(callbacks: ClipboardViewCallbacks) {
    this.cb = callbacks;
    this.container = el("div", "clip-stage");
    this.render();
  }

  get element(): HTMLElement {
    return this.container;
  }

  setHubContext(
    sessions: PeerSessionView[],
    activeTargetId: string | null,
    localDeviceName: string,
  ): void {
    this.sessions = sessions;
    this.activeTargetId = activeTargetId;
    this.localDeviceName = localDeviceName || "This PC";
    this.render();
  }

  setSnapshot(snapshot: ClipboardSnapshot): void {
    this.snapshot = snapshot;
    this.render();
  }

  dispose(): void {
    if (this.copiedTimer !== null) {
      window.clearTimeout(this.copiedTimer);
      this.copiedTimer = null;
    }
  }

  private resolveSelectedSession(): PeerSessionView | null {
    const targetId = this.selectedPeerOverride ?? this.activeTargetId;
    return (
      this.sessions.find((s) => s.device.deviceId === targetId) ??
      this.sessions[0] ??
      null
    );
  }

  private resolveBeamTarget(): BeamTarget {
    if (this.broadcastToAll) {
      return { type: "allOnline" };
    }
    const selected = this.resolveSelectedSession();
    return {
      type: "active",
      deviceId: selected ? selected.device.deviceId : null,
    };
  }

  private updateByteCounter(): void {
    const bytes = textEncoder.encode(this.bufferText).length;
    const overLimit = bytes > MAX_WS_BYTES;
    if (this.byteCounterEl) {
      this.byteCounterEl.textContent = `${bytes} B / 64 KB`;
      this.byteCounterEl.classList.toggle("danger", overLimit);
    }
    if (this.composerTextarea) {
      this.composerTextarea.classList.toggle("over-limit", overLimit);
    }
    if (this.beamButtonEl) {
      this.beamButtonEl.disabled =
        this.isBeaming || overLimit || this.bufferText.trim().length === 0;
    }
  }

  private render(): void {
    const grid = el("div", "clip-grid");
    grid.appendChild(this.buildComposerPanel());
    grid.appendChild(this.buildHistoryPanel());
    this.container.replaceChildren(grid);
    this.updateByteCounter();
  }

  private buildComposerPanel(): HTMLElement {
    const panel = el("section", "clip-panel glass-panel");
    const selected = this.resolveSelectedSession();
    const autoSyncEnabled =
      selected !== null &&
      this.snapshot.autoSyncPeerIds.includes(selected.device.deviceId);
    const targetLabel = this.broadcastToAll
      ? "All Online"
      : selected?.device.deviceName ?? "Phone";

    // Header
    const header = el("div", "clip-header");
    const titles = el("div");
    titles.appendChild(el("h2", "clip-title", "Clipboard Beam"));
    titles.appendChild(
      el(
        "p",
        "clip-subtitle",
        "Instant UTF-8 text & deep-link relay over TLS 1.3",
      ),
    );
    header.appendChild(titles);

    const autoBtn = el(
      "button",
      `btn btn-sm clip-autosync-btn${autoSyncEnabled ? " on" : ""}`,
    ) as HTMLButtonElement;
    autoBtn.type = "button";
    autoBtn.disabled = selected === null;
    autoBtn.appendChild(el("span", "status-dot"));
    autoBtn.appendChild(
      document.createTextNode(
        autoSyncEnabled ? "Auto-Sync: On" : "Auto-Sync: Off",
      ),
    );
    autoBtn.addEventListener("click", () => {
      if (!selected) return;
      void this.cb.onSetAutoSync(selected.device.deviceId, !autoSyncEnabled);
    });
    header.appendChild(autoBtn);
    panel.appendChild(header);

    // Target selector row
    const targetBar = el("div", "clip-target-bar");
    targetBar.appendChild(el("span", "clip-target-label", "Target:"));
    const chipRow = el("div", "clip-target-chips");

    for (const session of this.sessions) {
      const online = session.status === "connected";
      const isSelected =
        !this.broadcastToAll &&
        selected?.device.deviceId === session.device.deviceId;
      const chip = el(
        "button",
        `clip-target-chip${isSelected ? " selected" : ""}`,
      ) as HTMLButtonElement;
      chip.type = "button";
      const dot = el("span", `clip-dot${online ? " online" : ""}`);
      chip.appendChild(dot);
      chip.appendChild(document.createTextNode(session.device.deviceName));
      if (online) {
        chip.appendChild(
          el("span", "clip-chip-ms mono", `${session.latencyMs ?? 1} ms`),
        );
      }
      chip.addEventListener("click", () => {
        this.broadcastToAll = false;
        this.selectedPeerOverride = session.device.deviceId;
        this.render();
      });
      chipRow.appendChild(chip);
    }

    const anyOnline = this.sessions.some((s) => s.status === "connected");
    const allChip = el(
      "button",
      `clip-target-chip${this.broadcastToAll ? " selected" : ""}`,
    ) as HTMLButtonElement;
    allChip.type = "button";
    allChip.appendChild(el("span", `clip-dot${anyOnline ? " online" : ""}`));
    allChip.appendChild(document.createTextNode("All Online"));
    allChip.addEventListener("click", () => {
      this.broadcastToAll = true;
      this.render();
    });
    chipRow.appendChild(allChip);

    targetBar.appendChild(chipRow);
    targetBar.appendChild(el("span", "clip-max-label mono", "Max 64 KB"));
    panel.appendChild(targetBar);

    // Payload label + byte counter
    const bufMeta = el("div", "clip-buffer-meta");
    bufMeta.appendChild(el("span", "clip-meta-label", "Payload buffer"));
    const byteCounter = el("span", "clip-byte-counter mono", "0 B / 64 KB");
    this.byteCounterEl = byteCounter;
    bufMeta.appendChild(byteCounter);
    panel.appendChild(bufMeta);

    // Monospace editor
    const textarea = el("textarea", "clip-textarea mono") as HTMLTextAreaElement;
    textarea.placeholder =
      "Type or paste text, terminal commands, or links to beam…";
    textarea.value = this.bufferText;
    textarea.addEventListener("input", () => {
      this.bufferText = textarea.value;
      this.updateByteCounter();
    });
    this.composerTextarea = textarea;
    panel.appendChild(textarea);

    // Action row
    const actions = el("div", "clip-actions");
    const leftActions = el("div", "clip-actions-left");

    const pasteBtn = el("button", "btn btn-sm", "Paste from PC") as HTMLButtonElement;
    pasteBtn.type = "button";
    pasteBtn.addEventListener("click", () => {
      void this.cb.onPasteLocal().then((val) => {
        if (val !== null) {
          this.bufferText = val;
          if (this.composerTextarea) {
            this.composerTextarea.value = val;
          }
          this.updateByteCounter();
        }
      });
    });
    leftActions.appendChild(pasteBtn);

    const pullBtn = el(
      "button",
      "btn btn-sm",
      this.isPulling ? "Pulling…" : "Pull",
    ) as HTMLButtonElement;
    pullBtn.type = "button";
    pullBtn.disabled = this.isPulling || selected === null;
    pullBtn.addEventListener("click", () => {
      this.isPulling = true;
      this.render();
      void this.cb
        .onPullClipboard(selected ? selected.device.deviceId : null)
        .then((item) => {
          if (item) {
            this.bufferText = item.content;
          }
        })
        .finally(() => {
          this.isPulling = false;
          this.render();
        });
    });
    leftActions.appendChild(pullBtn);

    const clearBtn = el("button", "btn btn-sm clip-clear-btn", "Clear") as HTMLButtonElement;
    clearBtn.type = "button";
    clearBtn.addEventListener("click", () => {
      this.bufferText = "";
      if (this.composerTextarea) this.composerTextarea.value = "";
      this.updateByteCounter();
    });
    leftActions.appendChild(clearBtn);

    const beamImgBtn = el(
      "button",
      "btn btn-sm",
      "Beam Image",
    ) as HTMLButtonElement;
    beamImgBtn.type = "button";
    beamImgBtn.disabled = this.isBeaming || selected === null;
    beamImgBtn.addEventListener("click", () => {
      this.isBeaming = true;
      this.render();
      void this.cb
        .onPushClipboardImage(this.resolveBeamTarget())
        .finally(() => {
          this.isBeaming = false;
          this.render();
        });
    });
    leftActions.appendChild(beamImgBtn);

    const pullImgBtn = el(
      "button",
      "btn btn-sm",
      "Pull Image",
    ) as HTMLButtonElement;
    pullImgBtn.type = "button";
    pullImgBtn.disabled = this.isPulling || selected === null;
    pullImgBtn.addEventListener("click", () => {
      this.isPulling = true;
      this.render();
      void this.cb
        .onPullClipboardImage(selected ? selected.device.deviceId : null)
        .finally(() => {
          this.isPulling = false;
          this.render();
        });
    });
    leftActions.appendChild(pullImgBtn);

    actions.appendChild(leftActions);

    const beamBtn = el(
      "button",
      "btn btn-pearl",
      `Beam to ${targetLabel}`,
    ) as HTMLButtonElement;
    beamBtn.type = "button";
    beamBtn.addEventListener("click", () => {
      const payload = this.bufferText;
      if (!payload.trim()) return;
      this.isBeaming = true;
      this.updateByteCounter();
      void this.cb
        .onPushClipboard(payload, this.resolveBeamTarget())
        .finally(() => {
          this.isBeaming = false;
          this.updateByteCounter();
        });
    });
    this.beamButtonEl = beamBtn;
    actions.appendChild(beamBtn);
    panel.appendChild(actions);

    panel.appendChild(el("div", "clip-divider"));

    // Quick URL section
    const urlHeader = el("div", "clip-url-header");
    const urlLeft = el("div", "clip-url-title-group");
    urlLeft.appendChild(el("span", "clip-dot beacon"));
    urlLeft.appendChild(
      el("span", "clip-url-title", "Quick URL & Deep-Link Beam"),
    );
    urlHeader.appendChild(urlLeft);
    urlHeader.appendChild(
      el("span", "clip-url-hint", "Opens directly in mobile browser"),
    );
    panel.appendChild(urlHeader);

    const urlRow = el("div", "clip-url-row");
    const urlInput = el("input", "clip-url-input mono") as HTMLInputElement;
    urlInput.type = "url";
    urlInput.placeholder = "https://example.com/...";
    urlInput.value = this.urlDraft;
    urlInput.addEventListener("input", () => {
      this.urlDraft = urlInput.value;
    });
    const submitUrl = (): void => {
      const trimmed = this.urlDraft.trim();
      if (!trimmed) return;
      this.isBeaming = true;
      void this.cb
        .onSendUrl(trimmed, this.resolveBeamTarget())
        .then(() => {
          this.urlDraft = "";
        })
        .finally(() => {
          this.isBeaming = false;
          this.render();
        });
    };
    urlInput.addEventListener("keydown", (e) => {
      if (e.key === "Enter") {
        e.preventDefault();
        submitUrl();
      }
    });
    urlRow.appendChild(urlInput);

    const openPhoneBtn = el(
      "button",
      "btn clip-url-btn",
      "Open on Phone",
    ) as HTMLButtonElement;
    openPhoneBtn.type = "button";
    openPhoneBtn.disabled = this.isBeaming;
    openPhoneBtn.addEventListener("click", submitUrl);
    urlRow.appendChild(openPhoneBtn);
    panel.appendChild(urlRow);

    return panel;
  }

  private buildHistoryPanel(): HTMLElement {
    const panel = el("section", "clip-panel glass-panel");

    const header = el("div", "clip-header");
    const titles = el("div");
    titles.appendChild(el("h2", "clip-title", "Recent Beams"));
    titles.appendChild(el("p", "clip-subtitle", "Bidirectional session feed"));
    header.appendChild(titles);

    const filterRail = el("div", "clip-filter-rail");
    const filters: Array<{ id: HistoryFilter; label: string }> = [
      { id: "all", label: "All" },
      { id: "incoming", label: "Incoming" },
      { id: "links", label: "Links" },
      { id: "images", label: "Images" },
    ];
    for (const f of filters) {
      const btn = el(
        "button",
        `clip-filter-pill${this.historyFilter === f.id ? " active" : ""}`,
        f.label,
      ) as HTMLButtonElement;
      btn.type = "button";
      btn.addEventListener("click", () => {
        this.historyFilter = f.id;
        this.render();
      });
      filterRail.appendChild(btn);
    }
    header.appendChild(filterRail);
    panel.appendChild(header);

    const filtered = this.snapshot.history.filter((item) => {
      if (this.historyFilter === "incoming") return item.direction === "incoming";
      if (this.historyFilter === "links") return item.kind === "url";
      if (this.historyFilter === "images") return item.kind === "image";
      return true;
    });

    const list = el("div", "clip-history-list");
    if (filtered.length === 0) {
      list.appendChild(
        el(
          "div",
          "clip-empty",
          "No clipboard or URL beams yet in this session.\nItems stay in memory only and clear on exit.",
        ),
      );
    } else {
      for (const item of filtered) {
        list.appendChild(this.buildHistoryCard(item));
      }
    }
    panel.appendChild(list);

    panel.appendChild(el("div", "clip-divider"));
    const footer = el("div", "clip-history-footer");
    footer.appendChild(
      el(
        "span",
        "clip-privacy-note",
        "Memory-only buffer · 0 bytes written to disk",
      ),
    );
    const clearHistoryBtn = el(
      "button",
      "btn btn-ghost-danger btn-sm",
      "Clear History",
    ) as HTMLButtonElement;
    clearHistoryBtn.type = "button";
    clearHistoryBtn.disabled = this.snapshot.history.length === 0;
    clearHistoryBtn.addEventListener("click", () => {
      void this.cb.onClearHistory();
    });
    footer.appendChild(clearHistoryBtn);
    panel.appendChild(footer);

    return panel;
  }

  private buildHistoryCard(item: ClipboardBeamItem): HTMLElement {
    const isIncoming = item.direction === "incoming";
    const isUrl = item.kind === "url";
    const isImage = item.kind === "image";
    const card = el(
      "article",
      `clip-history-card${isIncoming && (isUrl || isImage) ? " url-incoming" : ""}`,
    );

    const top = el("div", "clip-card-top");
    top.appendChild(
      el("span", `clip-dot${isUrl || isImage ? " beacon" : " online"}`),
    );
    const fromName = isIncoming ? item.peerDeviceName : this.localDeviceName;
    const toName = isIncoming ? this.localDeviceName : item.peerDeviceName;
    top.appendChild(el("span", "clip-route", `${fromName} → ${toName}`));

    const badgeLabel = isImage
      ? "IMAGE"
      : isUrl
        ? "URL"
        : item.isAutoSync
          ? "AUTO"
          : "TEXT";
    const badgeVariant = isUrl || isImage ? "beacon" : "success";
    top.appendChild(
      el("span", `status-pill ${badgeVariant} mono clip-kind-pill`, badgeLabel),
    );
    top.appendChild(
      el("span", "clip-time mono", formatRelativeTime(item.timestampMs)),
    );
    card.appendChild(top);

    if (isImage) {
      if (item.thumbnailBase64 && item.thumbnailBase64.length > 0) {
        const img = el("img", "clip-image-thumb") as HTMLImageElement;
        img.alt = "Clipboard PNG preview";
        img.src = `data:image/png;base64,${item.thumbnailBase64}`;
        card.appendChild(img);
      } else {
        card.appendChild(
          el("div", "clip-image-meta mono", "PNG preview unavailable (memory cleared)"),
        );
      }
      const dims =
        item.imageWidth && item.imageHeight
          ? `${item.imageWidth}×${item.imageHeight}`
          : "";
      const sizeStr = formatImageSize(item.imageSizeBytes);
      const metaText = [dims, sizeStr, "PNG"].filter(Boolean).join(" · ");
      card.appendChild(el("div", "clip-image-meta mono", metaText));
    } else {
      const body = el("pre", "clip-card-content mono", item.content);
      card.appendChild(body);
    }

    const actions = el("div", "clip-card-actions");
    if (isUrl) {
      const openBtn = el(
        "button",
        "btn btn-sm clip-url-btn",
        "Open in Browser",
      ) as HTMLButtonElement;
      openBtn.type = "button";
      openBtn.addEventListener("click", () => {
        void this.cb.onOpenUrlLocally(item.content);
      });
      actions.appendChild(openBtn);
    }

    if (!isIncoming && !isImage) {
      const rebeamBtn = el("button", "btn btn-sm", "Re-beam") as HTMLButtonElement;
      rebeamBtn.type = "button";
      rebeamBtn.addEventListener("click", () => {
        const target = this.resolveBeamTarget();
        if (isUrl) {
          void this.cb.onSendUrl(item.content, target);
        } else {
          void this.cb.onPushClipboard(item.content, target);
        }
      });
      actions.appendChild(rebeamBtn);
    }

    const isCopied = this.copiedItemId === item.id;
    const copyBtn = el(
      "button",
      `btn btn-sm${isCopied ? " clip-copied" : ""}`,
      isCopied ? "Copied" : isImage ? "Copy Image" : "Copy",
    ) as HTMLButtonElement;
    copyBtn.type = "button";
    copyBtn.disabled = isImage && !item.imageId;
    copyBtn.addEventListener("click", () => {
      const op = isImage && item.imageId
        ? this.cb.onCopyImageLocally(item.imageId)
        : this.cb.onCopyLocally(item.content);
      void op.then((copied) => {
        if (!copied) return;
        this.copiedItemId = item.id;
        if (this.copiedTimer !== null) window.clearTimeout(this.copiedTimer);
        this.copiedTimer = window.setTimeout(() => {
          this.copiedItemId = null;
          this.copiedTimer = null;
          this.render();
        }, 1800);
        this.render();
      });
    });
    actions.appendChild(copyBtn);

    card.appendChild(actions);
    return card;
  }
}
