import type {
  MediaAction,
  PowerMode,
  RemoteSnapshot,
} from "../../ipc/tauri_bridge";

export interface RemoteViewCallbacks {
  onMediaCommand: (
    action: MediaAction,
    volumePercent?: number,
  ) => Promise<void>;
  onSchedulePower: (mode: PowerMode, durationSec: number) => Promise<void>;
  onCancelPower: () => Promise<void>;
  onRefreshState: () => Promise<void>;
}

const PRESET_MINUTES = [15, 30, 60, 90];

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

function formatRemaining(totalSec: number): string {
  const clamped = Math.max(0, Math.floor(totalSec));
  const hours = Math.floor(clamped / 3600);
  const minutes = Math.floor((clamped % 3600) / 60);
  const seconds = clamped % 60;
  const mm = String(minutes).padStart(2, "0");
  const ss = String(seconds).padStart(2, "0");
  if (hours > 0) {
    return `${String(hours).padStart(2, "0")}:${mm}:${ss}`;
  }
  return `${mm}:${ss}`;
}

/**
 * Optical Glass v5 Universal PC Media Engine & Sleep/Shutdown Remote view.
 * Strictly zero `innerHTML`: all window titles and device names use `textContent`.
 */
export class RemoteView {
  readonly element: HTMLElement;
  private readonly cb: RemoteViewCallbacks;

  private readonly playerPill: HTMLSpanElement;
  private readonly playerTitleEl: HTMLDivElement;
  private readonly muteBtn: HTMLButtonElement;
  private readonly volumeLabel: HTMLSpanElement;
  private readonly volumeSlider: HTMLInputElement;

  private readonly powerStatusPill: HTMLSpanElement;
  private readonly powerSubtitle: HTMLParagraphElement;
  private readonly countdownBox: HTMLDivElement;
  private readonly countdownLabel: HTMLSpanElement;
  private readonly countdownValue: HTMLDivElement;
  private readonly cancelTimerBtn: HTMLButtonElement;
  private readonly sleepModeBtn: HTMLButtonElement;
  private readonly shutdownModeBtn: HTMLButtonElement;
  private readonly presetRow: HTMLDivElement;
  private readonly scheduleBtn: HTMLButtonElement;

  private readonly grid: HTMLDivElement;
  private readonly subTabMediaBtn: HTMLButtonElement;
  private readonly subTabInputBtn: HTMLButtonElement;
  private readonly subTabHudBtn: HTMLButtonElement;
  private readonly bodySlot: HTMLDivElement;
  private inputMount: HTMLElement | null = null;
  private hudMount: HTMLElement | null = null;
  private activeSubTab: "media" | "input" | "hud" = "media";

  private modalEl: HTMLDivElement | null = null;
  private localDeviceName = "This PC";
  private selectedMode: PowerMode = "sleep";
  private selectedMinutes = 30;
  private draggingVolume: number | null = null;
  private snapshot: RemoteSnapshot = {
    media: {
      volumePercent: 50,
      isMuted: false,
      activePlayerName: "System Audio",
      activePlayerTitle: "Ready for playback",
      playerKind: "unknown",
    },
    power: {
      active: false,
      mode: null,
      remainingSec: 0,
      endsAtMs: null,
    },
  };

  constructor(callbacks: RemoteViewCallbacks) {
    this.cb = callbacks;
    this.element = el("section", "remote-view");

    const subTabRow = el("div", "remote-subtabs");
    const pillBar = el("div", "remote-subtab-bar");
    this.subTabMediaBtn = el(
      "button",
      "remote-subtab-pill active",
      "Media & Power",
    );
    this.subTabMediaBtn.type = "button";
    this.subTabMediaBtn.addEventListener("click", () => {
      this.activeSubTab = "media";
      this.syncSubTab();
    });
    this.subTabInputBtn = el(
      "button",
      "remote-subtab-pill",
      "Trackpad & Hotkeys",
    );
    this.subTabInputBtn.type = "button";
    this.subTabInputBtn.addEventListener("click", () => {
      this.activeSubTab = "input";
      this.syncSubTab();
    });
    this.subTabHudBtn = el("button", "remote-subtab-pill", "HUD & WoL");
    this.subTabHudBtn.type = "button";
    this.subTabHudBtn.addEventListener("click", () => {
      this.activeSubTab = "hud";
      this.syncSubTab();
    });
    pillBar.appendChild(this.subTabMediaBtn);
    pillBar.appendChild(this.subTabInputBtn);
    pillBar.appendChild(this.subTabHudBtn);
    subTabRow.appendChild(pillBar);
    this.element.appendChild(subTabRow);

    this.bodySlot = el("div", "remote-body-slot");
    const grid = el("div", "remote-grid");
    this.grid = grid;

    // Left Card: Universal Media Engine
    const mediaCard = el("div", "remote-card glass-panel");
    const mediaHeader = el("div", "remote-card-header");
    mediaHeader.appendChild(
      el("h2", "remote-card-title", "Universal Media Engine"),
    );
    this.playerPill = el("span", "status-pill success mono", "System Audio");
    mediaHeader.appendChild(this.playerPill);
    mediaCard.appendChild(mediaHeader);

    mediaCard.appendChild(
      el(
        "p",
        "remote-card-sub",
        "Tier 1 Global Keys · Tier 2 Targeted Seek · Tier 3 Core Audio",
      ),
    );

    const detectedBox = el("div", "remote-inset");
    detectedBox.appendChild(el("span", "remote-kicker", "NOW DETECTED"));
    this.playerTitleEl = el("div", "remote-now-title", "Ready for playback");
    detectedBox.appendChild(this.playerTitleEl);
    mediaCard.appendChild(detectedBox);

    const transportRow = el("div", "remote-transport-row");
    const prevBtn = el("button", "remote-circle-btn", "⏮");
    prevBtn.type = "button";
    prevBtn.title = "Previous track";
    prevBtn.addEventListener("click", () => {
      void this.cb.onMediaCommand("prev");
    });

    const playBtn = el("button", "remote-play-btn", "⏯");
    playBtn.type = "button";
    playBtn.title = "Play or pause";
    playBtn.addEventListener("click", () => {
      void this.cb.onMediaCommand("play_pause");
    });

    const nextBtn = el("button", "remote-circle-btn", "⏭");
    nextBtn.type = "button";
    nextBtn.title = "Next track";
    nextBtn.addEventListener("click", () => {
      void this.cb.onMediaCommand("next");
    });

    transportRow.appendChild(prevBtn);
    transportRow.appendChild(playBtn);
    transportRow.appendChild(nextBtn);
    mediaCard.appendChild(transportRow);

    const seekRow = el("div", "remote-seek-row");
    const seekItems: Array<{ label: string; action: MediaAction }> = [
      { label: "-30s", action: "seek_back_long" },
      { label: "-5s", action: "seek_back" },
      { label: "+5s", action: "seek_forward" },
      { label: "+30s", action: "seek_forward_long" },
    ];
    for (const item of seekItems) {
      const btn = el("button", "btn btn-sm remote-seek-btn mono", item.label);
      btn.type = "button";
      btn.addEventListener("click", () => {
        void this.cb.onMediaCommand(item.action);
      });
      seekRow.appendChild(btn);
    }
    mediaCard.appendChild(seekRow);

    // Master Volume panel
    const volumeBox = el("div", "remote-inset remote-volume-box");
    this.muteBtn = el("button", "remote-mute-btn", "🔊");
    this.muteBtn.type = "button";
    this.muteBtn.title = "Toggle mute";
    this.muteBtn.addEventListener("click", () => {
      void this.cb.onMediaCommand("mute_toggle");
    });
    volumeBox.appendChild(this.muteBtn);

    const volumeCol = el("div", "remote-volume-col");
    const volumeTop = el("div", "remote-volume-top");
    volumeTop.appendChild(el("span", "remote-volume-name", "Master Volume"));
    this.volumeLabel = el("span", "remote-volume-val mono", "50%");
    volumeTop.appendChild(this.volumeLabel);
    volumeCol.appendChild(volumeTop);

    this.volumeSlider = el("input", "remote-slider");
    this.volumeSlider.type = "range";
    this.volumeSlider.min = "0";
    this.volumeSlider.max = "100";
    this.volumeSlider.value = "50";
    this.volumeSlider.addEventListener("input", () => {
      this.draggingVolume = Number(this.volumeSlider.value);
      this.renderVolumeOnly();
    });
    this.volumeSlider.addEventListener("change", () => {
      const next = Math.round(Number(this.volumeSlider.value));
      this.draggingVolume = null;
      void this.cb.onMediaCommand("volume_set", next);
    });
    volumeCol.appendChild(this.volumeSlider);
    volumeBox.appendChild(volumeCol);
    mediaCard.appendChild(volumeBox);

    const mediaFooter = el("div", "remote-card-footer");
    const refreshBtn = el("button", "btn btn-sm", "Refresh Player");
    refreshBtn.type = "button";
    refreshBtn.addEventListener("click", () => {
      void this.cb.onRefreshState();
    });
    mediaFooter.appendChild(refreshBtn);
    mediaCard.appendChild(mediaFooter);

    grid.appendChild(mediaCard);

    // Right Card: Sleep & Shutdown Timer
    const powerCard = el("div", "remote-card glass-panel");
    const powerHeader = el("div", "remote-card-header");
    powerHeader.appendChild(
      el("h2", "remote-card-title", "Sleep & Shutdown Timer"),
    );
    this.powerStatusPill = el("span", "status-pill muted", "Idle");
    powerHeader.appendChild(this.powerStatusPill);
    powerCard.appendChild(powerHeader);

    this.powerSubtitle = el(
      "p",
      "remote-card-sub",
      `Synced live with all connected phones for ${this.localDeviceName}.`,
    );
    powerCard.appendChild(this.powerSubtitle);

    this.countdownBox = el("div", "remote-inset remote-countdown-box");
    this.countdownLabel = el("span", "remote-kicker", "NO ACTIVE TIMER");
    this.countdownValue = el("div", "remote-countdown-value mono", "00:00");
    this.cancelTimerBtn = el(
      "button",
      "btn btn-sm btn-ghost-danger remote-cancel-btn",
      "Cancel Timer",
    );
    this.cancelTimerBtn.type = "button";
    this.cancelTimerBtn.style.display = "none";
    this.cancelTimerBtn.addEventListener("click", () => {
      void this.cb.onCancelPower();
    });
    this.countdownBox.appendChild(this.countdownLabel);
    this.countdownBox.appendChild(this.countdownValue);
    this.countdownBox.appendChild(this.cancelTimerBtn);
    powerCard.appendChild(this.countdownBox);

    const modeRow = el("div", "remote-mode-row");
    this.sleepModeBtn = el("button", "remote-mode-btn", "Sleep");
    this.sleepModeBtn.type = "button";
    this.sleepModeBtn.addEventListener("click", () => {
      this.selectedMode = "sleep";
      this.renderPowerControls();
    });

    this.shutdownModeBtn = el(
      "button",
      "remote-mode-btn danger",
      "Shutdown",
    );
    this.shutdownModeBtn.type = "button";
    this.shutdownModeBtn.addEventListener("click", () => {
      this.selectedMode = "shutdown";
      this.renderPowerControls();
    });
    modeRow.appendChild(this.sleepModeBtn);
    modeRow.appendChild(this.shutdownModeBtn);
    powerCard.appendChild(modeRow);

    this.presetRow = el("div", "remote-preset-row");
    powerCard.appendChild(this.presetRow);

    this.scheduleBtn = el("button", "btn btn-pearl remote-schedule-btn");
    this.scheduleBtn.type = "button";
    this.scheduleBtn.addEventListener("click", () => {
      if (this.selectedMode === "shutdown") {
        this.openConfirmShutdownModal();
      } else {
        void this.cb.onSchedulePower("sleep", this.selectedMinutes * 60);
      }
    });
    powerCard.appendChild(this.scheduleBtn);

    grid.appendChild(powerCard);
    this.bodySlot.appendChild(grid);
    this.element.appendChild(this.bodySlot);
    this.render();
  }

  setInputElement(element: HTMLElement): void {
    this.inputMount = element;
    if (this.activeSubTab === "input") {
      this.syncSubTab();
    }
  }

  setHudElement(element: HTMLElement): void {
    this.hudMount = element;
    if (this.activeSubTab === "hud") {
      this.syncSubTab();
    }
  }

  private syncSubTab(): void {
    this.subTabMediaBtn.classList.toggle("active", this.activeSubTab === "media");
    this.subTabInputBtn.classList.toggle("active", this.activeSubTab === "input");
    this.subTabHudBtn.classList.toggle("active", this.activeSubTab === "hud");
    if (this.activeSubTab === "input" && this.inputMount) {
      this.bodySlot.replaceChildren(this.inputMount);
    } else if (this.activeSubTab === "hud" && this.hudMount) {
      this.bodySlot.replaceChildren(this.hudMount);
    } else {
      this.bodySlot.replaceChildren(this.grid);
    }
  }

  setLocalDeviceName(name: string): void {
    const clean = name.trim() || "This PC";
    this.localDeviceName = clean;
    this.powerSubtitle.textContent = `Synced live with all connected phones for ${clean}.`;
  }

  setSnapshot(snapshot: RemoteSnapshot): void {
    this.snapshot = snapshot;
    this.render();
  }

  private render(): void {
    const { media, power } = this.snapshot;
    this.playerPill.textContent = media.activePlayerName || "System Audio";
    this.playerTitleEl.textContent =
      media.activePlayerTitle || "Ready for playback";
    this.renderVolumeOnly();

    if (power.active) {
      const isShutdown = power.mode === "shutdown";
      this.powerStatusPill.className = `status-pill ${isShutdown ? "danger" : "warning"}`;
      this.powerStatusPill.textContent = isShutdown
        ? "Shutdown Armed"
        : "Sleep Armed";
      this.countdownBox.className = `remote-inset remote-countdown-box ${isShutdown ? "danger" : "warning"}`;
      this.countdownLabel.textContent = isShutdown
        ? "SHUTTING DOWN IN"
        : "SLEEPING IN";
      this.countdownValue.textContent = formatRemaining(power.remainingSec);
      this.countdownValue.classList.add("active");
      this.cancelTimerBtn.style.display = "inline-flex";
    } else {
      this.powerStatusPill.className = "status-pill muted";
      this.powerStatusPill.textContent = "Idle";
      this.countdownBox.className = "remote-inset remote-countdown-box";
      this.countdownLabel.textContent = "NO ACTIVE TIMER";
      this.countdownValue.textContent = "00:00";
      this.countdownValue.classList.remove("active");
      this.cancelTimerBtn.style.display = "none";
    }

    this.renderPowerControls();
  }

  private renderVolumeOnly(): void {
    const media = this.snapshot.media;
    const shown = Math.round(this.draggingVolume ?? media.volumePercent);
    const muted = media.isMuted;
    this.volumeSlider.value = String(shown);
    this.volumeSlider.classList.toggle("muted", muted);
    this.muteBtn.classList.toggle("muted", muted);
    this.muteBtn.textContent = muted || shown === 0 ? "🔇" : "🔊";
    this.volumeLabel.textContent = muted ? "Muted" : `${shown}%`;
    this.volumeLabel.classList.toggle("muted", muted);
  }

  private renderPowerControls(): void {
    this.sleepModeBtn.classList.toggle("active", this.selectedMode === "sleep");
    this.shutdownModeBtn.classList.toggle(
      "active",
      this.selectedMode === "shutdown",
    );

    const chips: HTMLElement[] = [];
    for (const minutes of PRESET_MINUTES) {
      const btn = el(
        "button",
        `remote-preset-btn mono${this.selectedMinutes === minutes ? " active" : ""}`,
        `${minutes}m`,
      );
      btn.type = "button";
      btn.addEventListener("click", () => {
        this.selectedMinutes = minutes;
        this.renderPowerControls();
      });
      chips.push(btn);
    }

    const isCustom = !PRESET_MINUTES.includes(this.selectedMinutes);
    const customBtn = el(
      "button",
      `remote-preset-btn mono${isCustom ? " active" : ""}`,
      isCustom ? `${this.selectedMinutes}m` : "Custom",
    );
    customBtn.type = "button";
    customBtn.addEventListener("click", () => this.openCustomMinutesModal());
    chips.push(customBtn);
    this.presetRow.replaceChildren(...chips);

    if (this.selectedMode === "shutdown") {
      this.scheduleBtn.className = "btn remote-schedule-btn danger";
      this.scheduleBtn.textContent = `Schedule Shutdown (${this.selectedMinutes} m)`;
    } else {
      this.scheduleBtn.className = "btn btn-pearl remote-schedule-btn";
      this.scheduleBtn.textContent = `Schedule Sleep (${this.selectedMinutes} m)`;
    }
  }

  private closeModal(): void {
    if (this.modalEl) {
      this.modalEl.remove();
      this.modalEl = null;
    }
  }

  private openCustomMinutesModal(): void {
    this.closeModal();
    const backdrop = el("div", "modal-backdrop");
    const card = el("div", "modal-card glass-panel");
    card.appendChild(el("h3", undefined, "Custom Timer Minutes"));
    card.appendChild(
      el("p", undefined, "Enter a duration between 1 and 1440 minutes (24h)."),
    );
    const input = el("input", "remote-modal-input mono");
    input.type = "number";
    input.min = "1";
    input.max = "1440";
    input.value = String(this.selectedMinutes);
    card.appendChild(input);

    const actions = el("div", "modal-actions");
    const cancelBtn = el("button", "btn btn-sm", "Cancel");
    cancelBtn.type = "button";
    cancelBtn.addEventListener("click", () => this.closeModal());

    const applyBtn = el("button", "btn btn-sm btn-pearl", "Apply");
    applyBtn.type = "button";
    applyBtn.addEventListener("click", () => {
      const parsed = Math.floor(Number(input.value));
      if (Number.isFinite(parsed) && parsed >= 1 && parsed <= 1440) {
        this.selectedMinutes = parsed;
        this.closeModal();
        this.renderPowerControls();
      }
    });
    actions.appendChild(cancelBtn);
    actions.appendChild(applyBtn);
    card.appendChild(actions);
    backdrop.appendChild(card);
    backdrop.addEventListener("click", (e) => {
      if (e.target === backdrop) this.closeModal();
    });
    this.modalEl = backdrop;
    document.body.appendChild(backdrop);
    input.focus();
  }

  private openConfirmShutdownModal(): void {
    this.closeModal();
    const backdrop = el("div", "modal-backdrop");
    const card = el("div", "modal-card glass-panel");
    card.appendChild(
      el("h3", undefined, `Shutdown ${this.localDeviceName}?`),
    );
    card.appendChild(
      el(
        "p",
        undefined,
        `This will arm a reversible shutdown countdown for ${this.selectedMinutes} minute${this.selectedMinutes === 1 ? "" : "s"}. You can cancel from either this PC or your phone at any time.`,
      ),
    );
    const actions = el("div", "modal-actions");
    const cancelBtn = el("button", "btn btn-sm", "Cancel");
    cancelBtn.type = "button";
    cancelBtn.addEventListener("click", () => this.closeModal());

    const confirmBtn = el(
      "button",
      "btn btn-sm btn-ghost-danger remote-confirm-danger",
      "Arm Shutdown",
    );
    confirmBtn.type = "button";
    confirmBtn.addEventListener("click", () => {
      const secs = this.selectedMinutes * 60;
      this.closeModal();
      void this.cb.onSchedulePower("shutdown", secs);
    });
    actions.appendChild(cancelBtn);
    actions.appendChild(confirmBtn);
    card.appendChild(actions);
    backdrop.appendChild(card);
    backdrop.addEventListener("click", (e) => {
      if (e.target === backdrop) this.closeModal();
    });
    this.modalEl = backdrop;
    document.body.appendChild(backdrop);
  }
}
