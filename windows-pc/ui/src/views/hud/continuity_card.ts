import type {
  ContinuitySettings,
  ContinuitySnapshot,
} from "../../ipc/tauri_bridge";

export interface ContinuityCardCallbacks {
  onUpdateSettings: (settings: ContinuitySettings) => Promise<void>;
  onRingPhone: () => Promise<void>;
  onStopRing: () => Promise<void>;
  onCopyOtp: (rawCode: string, formattedCode: string) => Promise<void>;
  onClearNotifications: () => Promise<void>;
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

/**
 * Optical Glass v5 Card 4: Smart Continuity & OTP Mirror.
 * Strictly zero `innerHTML`: all SMS/notification titles, bodies, app names,
 * peer names, and OTP codes render exclusively via `textContent`.
 */
export class ContinuityCard {
  readonly element: HTMLElement;
  private readonly cb: ContinuityCardCallbacks;

  private readonly ringBtn: HTMLButtonElement;
  private readonly autoPauseSub: HTMLDivElement;
  private readonly autoPauseBtn: HTMLButtonElement;
  private readonly autoResumeChip: HTMLButtonElement;
  private readonly autoCopyChip: HTMLButtonElement;
  private readonly otpBar: HTMLDivElement;

  private hasOnlinePeer = false;
  private copiedTimer: number | null = null;
  private copiedCode: string | null = null;
  private snapshot: ContinuitySnapshot = {
    settings: {
      autoPauseOnCall: true,
      autoResumeAfterCall: false,
      autoCopyOtp: false,
    },
    status: {
      activeCallState: "idle",
      activeCallPeerName: null,
      pausedByCall: false,
      isPhoneRinging: false,
      ringingPeerDeviceId: null,
      latestOtp: null,
      latestOtpFormatted: null,
    },
    notifications: [],
  };

  constructor(callbacks: ContinuityCardCallbacks) {
    this.cb = callbacks;
    this.element = el("div", "remote-card glass-panel cont-card");

    const header = el("div", "remote-card-header");
    header.appendChild(
      el("h2", "remote-card-title", "Smart Continuity & OTP Mirror"),
    );
    this.ringBtn = el("button", "btn btn-sm", "Find My Phone");
    this.ringBtn.type = "button";
    this.ringBtn.addEventListener("click", () => {
      if (this.snapshot.status.isPhoneRinging) {
        void this.cb.onStopRing();
      } else {
        void this.cb.onRingPhone();
      }
    });
    header.appendChild(this.ringBtn);
    this.element.appendChild(header);

    this.element.appendChild(
      el(
        "p",
        "remote-card-sub",
        "Call auto-pause, instant OTP copy & Find My Phone",
      ),
    );

    const toggleRow = el("div", "cont-toggle-row");
    const toggleInfo = el("div", "cont-toggle-info");
    toggleInfo.appendChild(
      el("div", "cont-toggle-title", "Auto-Pause Movie on Incoming Call"),
    );
    this.autoPauseSub = el(
      "div",
      "cont-toggle-sub",
      "Pauses PC media when your phone rings",
    );
    toggleInfo.appendChild(this.autoPauseSub);

    this.autoPauseBtn = el("button", "status-pill success cont-pill-btn", "ON");
    this.autoPauseBtn.type = "button";
    this.autoPauseBtn.addEventListener("click", () => {
      void this.cb.onUpdateSettings({
        ...this.snapshot.settings,
        autoPauseOnCall: !this.snapshot.settings.autoPauseOnCall,
      });
    });

    toggleRow.appendChild(toggleInfo);
    toggleRow.appendChild(this.autoPauseBtn);
    this.element.appendChild(toggleRow);

    const chipsRow = el("div", "cont-chips-row");
    this.autoResumeChip = el("button", "cont-chip", "Auto-Resume after Call");
    this.autoResumeChip.type = "button";
    this.autoResumeChip.addEventListener("click", () => {
      void this.cb.onUpdateSettings({
        ...this.snapshot.settings,
        autoResumeAfterCall: !this.snapshot.settings.autoResumeAfterCall,
      });
    });

    this.autoCopyChip = el("button", "cont-chip", "Auto-Copy OTP to Clipboard");
    this.autoCopyChip.type = "button";
    this.autoCopyChip.addEventListener("click", () => {
      void this.cb.onUpdateSettings({
        ...this.snapshot.settings,
        autoCopyOtp: !this.snapshot.settings.autoCopyOtp,
      });
    });

    chipsRow.appendChild(this.autoResumeChip);
    chipsRow.appendChild(this.autoCopyChip);
    this.element.appendChild(chipsRow);

    this.otpBar = el("div", "cont-otp-bar");
    this.element.appendChild(this.otpBar);

    this.render();
  }

  setSnapshot(snapshot: ContinuitySnapshot): void {
    this.snapshot = snapshot;
    this.render();
  }

  setHasOnlinePeer(online: boolean): void {
    this.hasOnlinePeer = online;
    this.renderRingButton();
  }

  private renderRingButton(): void {
    const ringing = this.snapshot.status.isPhoneRinging;
    this.ringBtn.textContent = ringing ? "Stop Ringing" : "Find My Phone";
    this.ringBtn.className = ringing ? "btn btn-sm btn-danger" : "btn btn-sm";
    this.ringBtn.disabled = !ringing && !this.hasOnlinePeer;
  }

  private render(): void {
    const { settings, status, notifications } = this.snapshot;
    this.renderRingButton();

    const hasActiveCall = status.activeCallState !== "idle";
    if (hasActiveCall) {
      const peer = status.activeCallPeerName || "phone";
      this.autoPauseSub.textContent = status.pausedByCall
        ? `Active call on ${peer} · Media paused`
        : `Active call on ${peer}`;
      this.autoPauseSub.className = "cont-toggle-sub active-call";
    } else {
      this.autoPauseSub.textContent = "Pauses PC media when your phone rings";
      this.autoPauseSub.className = "cont-toggle-sub";
    }

    this.autoPauseBtn.textContent = settings.autoPauseOnCall ? "ON" : "OFF";
    this.autoPauseBtn.className = `status-pill ${
      settings.autoPauseOnCall ? "success" : "muted"
    } cont-pill-btn`;

    this.autoResumeChip.className = `cont-chip${
      settings.autoResumeAfterCall ? " active" : ""
    }`;
    this.autoCopyChip.className = `cont-chip${
      settings.autoCopyOtp ? " active" : ""
    }`;

    const latest = notifications[0] ?? null;
    if (!latest) {
      this.otpBar.replaceChildren(
        el(
          "div",
          "cont-otp-empty",
          "Phone OTPs & mirrored notifications appear here (memory-only).",
        ),
      );
      return;
    }

    const row = el("div", "cont-otp-row");
    const info = el("div", "cont-otp-info");
    const metaTitle = latest.title
      ? `${latest.appName} · ${latest.title}`
      : latest.appName;
    info.appendChild(el("div", "cont-otp-title", metaTitle));
    info.appendChild(el("div", "cont-otp-body", latest.body || ""));

    const actions = el("div", "cont-otp-actions");
    if (latest.otpCode && latest.otpCode.length > 0) {
      const raw = latest.otpCode;
      const formatted = latest.formattedOtp || raw;
      const isCopied = this.copiedCode === raw;
      const copyBtn = el(
        "button",
        `btn btn-sm cont-copy-btn mono${isCopied ? " copied" : ""}`,
        isCopied ? "Copied" : `Copy OTP ${formatted}`,
      );
      copyBtn.type = "button";
      copyBtn.addEventListener("click", () => {
        void this.cb.onCopyOtp(raw, formatted).then(() => {
          this.copiedCode = raw;
          if (this.copiedTimer !== null) {
            window.clearTimeout(this.copiedTimer);
          }
          this.copiedTimer = window.setTimeout(() => {
            this.copiedCode = null;
            this.copiedTimer = null;
            this.render();
          }, 1600);
          this.render();
        });
      });
      actions.appendChild(copyBtn);
    }

    const clearBtn = el("button", "btn btn-sm cont-clear-btn", "✕");
    clearBtn.type = "button";
    clearBtn.title = "Clear mirrored notifications";
    clearBtn.setAttribute("aria-label", "Clear mirrored notifications");
    clearBtn.addEventListener("click", () => {
      void this.cb.onClearNotifications();
    });
    actions.appendChild(clearBtn);

    row.appendChild(info);
    row.appendChild(actions);
    this.otpBar.replaceChildren(row);
  }
}
