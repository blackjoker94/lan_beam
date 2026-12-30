import type {
  AudioEndpointCategory,
  AudioOutputDevice,
  HudSnapshot,
  PeerSessionView,
} from "../../ipc/tauri_bridge";

export interface HudViewCallbacks {
  onRefresh: () => Promise<void>;
  onSwitchAudio: (endpointId: string, endpointName: string) => Promise<void>;
  onWakeDevice: (
    deviceName: string,
    macAddress: string,
    lastKnownHost: string | null,
  ) => Promise<void>;
}

const SVG_NS = "http://www.w3.org/2000/svg";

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

function svgEl<K extends keyof SVGElementTagNameMap>(
  tag: K,
  attrs: Record<string, string | number> = {},
): SVGElementTagNameMap[K] {
  const node = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs)) {
    node.setAttribute(k, String(v));
  }
  return node;
}

function formatUptime(totalSec: number): string {
  const safe = Math.max(0, Math.floor(totalSec));
  const h = String(Math.floor(safe / 3600)).padStart(2, "0");
  const m = String(Math.floor((safe % 3600) / 60)).padStart(2, "0");
  const s = String(safe % 60).padStart(2, "0");
  return `${h}:${m}:${s}`;
}

function splitEndpointName(raw: string): { title: string; subtitle: string } {
  const trimmed = raw.trim();
  const open = trimmed.indexOf("(");
  const close = trimmed.lastIndexOf(")");
  if (open > 0 && close > open) {
    const title = trimmed.slice(0, open).trim();
    const subtitle = trimmed.slice(open + 1, close).trim();
    if (title.length > 0) return { title, subtitle };
  }
  return { title: trimmed, subtitle: "" };
}

function categoryGlyph(cat: AudioEndpointCategory): string {
  switch (cat) {
    case "headphones":
      return "🎧";
    case "hdmi_tv":
      return "📺";
    case "bluetooth":
      return "ᛒ";
    case "usb":
      return "ψ";
    case "speakers":
      return "🔊";
    case "other":
      return "♪";
  }
}

function buildGauge(
  fraction: number,
  valueLabel: string,
  caption: string,
  strokeColor: string,
): HTMLDivElement {
  const clamped = Math.max(0, Math.min(1, Number.isFinite(fraction) ? fraction : 0));
  const r = 34;
  const circ = 2 * Math.PI * r;
  const dashOffset = circ * (1 - clamped);

  const wrap = el("div", "hud-gauge");
  const ring = el("div", "hud-gauge-ring");
  const svg = svgEl("svg", { viewBox: "0 0 84 84", width: 84, height: 84 });
  svg.appendChild(
    svgEl("circle", {
      cx: 42,
      cy: 42,
      r,
      fill: "none",
      stroke: "rgba(255,255,255,0.08)",
      "stroke-width": 7,
    }),
  );
  svg.appendChild(
    svgEl("circle", {
      cx: 42,
      cy: 42,
      r,
      fill: "none",
      stroke: strokeColor,
      "stroke-width": 7,
      "stroke-linecap": "round",
      "stroke-dasharray": circ.toFixed(2),
      "stroke-dashoffset": dashOffset.toFixed(2),
      transform: "rotate(-90 42 42)",
    }),
  );
  ring.appendChild(svg);
  ring.appendChild(el("span", "hud-gauge-val mono", valueLabel));
  wrap.appendChild(ring);
  wrap.appendChild(el("span", "hud-gauge-cap", caption));
  return wrap;
}

/**
 * Optical Glass v5 System HUD, Audio Output Switcher & Wake-on-LAN panel.
 * Strictly zero `innerHTML`: all peer/endpoint labels render via `textContent`.
 */
export class HudView {
  readonly element: HTMLElement;
  private readonly cb: HudViewCallbacks;

  private readonly batteryPill: HTMLSpanElement;
  private readonly gaugesRow: HTMLDivElement;
  private readonly hostLabelEl: HTMLSpanElement;
  private readonly uptimeEl: HTMLSpanElement;
  private readonly audioGrid: HTMLDivElement;
  private readonly wolList: HTMLDivElement;
  private readonly continuitySlot: HTMLDivElement;

  private modalEl: HTMLDivElement | null = null;
  private peers: PeerSessionView[] = [];
  private busyAudioId: string | null = null;
  private snapshot: HudSnapshot = {
    telemetry: {
      cpuPercent: 0,
      ramUsedMb: 0,
      ramTotalMb: 0,
      diskFreeGb: 0,
      diskTotalGb: 0,
      uptimeSec: 0,
      hostLabel: "",
    },
    audioOutputs: [],
    peerBatteries: [],
  };

  constructor(callbacks: HudViewCallbacks) {
    this.cb = callbacks;
    this.element = el("div", "hud-layout");

    const topRow = el("div", "remote-grid");

    // Card 1: System Telemetry HUD
    const telCard = el("div", "remote-card glass-panel");
    const telHeader = el("div", "remote-card-header");
    telHeader.appendChild(
      el("h2", "remote-card-title", "System Telemetry HUD"),
    );
    this.batteryPill = el("span", "status-pill success mono");
    this.batteryPill.style.display = "none";
    telHeader.appendChild(this.batteryPill);
    telCard.appendChild(telHeader);
    telCard.appendChild(
      el(
        "p",
        "remote-card-sub",
        "Live host load & linked device battery",
      ),
    );

    this.gaugesRow = el("div", "hud-gauges-row");
    telCard.appendChild(this.gaugesRow);

    const telFooter = el("div", "hud-tel-footer");
    this.hostLabelEl = el("span", "hud-muted-text", "Local Host");
    const rightMeta = el("div", "hud-tel-right");
    this.uptimeEl = el("span", "hud-muted-text mono", "Uptime 00:00:00");
    const refreshBtn = el("button", "btn btn-sm", "Refresh");
    refreshBtn.type = "button";
    refreshBtn.addEventListener("click", () => {
      void this.cb.onRefresh();
    });
    rightMeta.appendChild(this.uptimeEl);
    rightMeta.appendChild(refreshBtn);
    telFooter.appendChild(this.hostLabelEl);
    telFooter.appendChild(rightMeta);
    telCard.appendChild(telFooter);
    topRow.appendChild(telCard);

    // Card 2: Audio Output Switcher
    const audioCard = el("div", "remote-card glass-panel");
    const audioHeader = el("div", "remote-card-header");
    audioHeader.appendChild(
      el("h2", "remote-card-title", "Audio Output Switcher"),
    );
    audioHeader.appendChild(el("span", "status-pill muted mono", "WASAPI"));
    audioCard.appendChild(audioHeader);
    audioCard.appendChild(
      el(
        "p",
        "remote-card-sub",
        "1-tap Windows Core Audio endpoint routing",
      ),
    );

    this.audioGrid = el("div", "hud-audio-grid");
    audioCard.appendChild(this.audioGrid);
    audioCard.appendChild(
      el("p", "hud-note", "Synced with Android More & Remote Deck"),
    );
    topRow.appendChild(audioCard);
    this.element.appendChild(topRow);

    // Card 3: Wake-on-LAN
    const wolCard = el("div", "remote-card glass-panel");
    const wolHeader = el("div", "remote-card-header");
    wolHeader.appendChild(el("h2", "remote-card-title", "Wake-on-LAN"));
    const wolRight = el("div", "hud-tel-right");
    wolRight.appendChild(el("span", "status-pill muted mono", "UDP :9"));
    const manualBtn = el("button", "btn btn-sm", "Wake by MAC");
    manualBtn.type = "button";
    manualBtn.addEventListener("click", () => this.openManualWakeModal());
    wolRight.appendChild(manualBtn);
    wolHeader.appendChild(wolRight);
    wolCard.appendChild(wolHeader);
    wolCard.appendChild(
      el(
        "p",
        "remote-card-sub",
        "Broadcast UDP magic packet on local subnet (requires WoL enabled in NIC & BIOS).",
      ),
    );

    this.wolList = el("div", "hud-wol-list");
    wolCard.appendChild(this.wolList);

    // Bottom 2-column row: Card 3 (Wake-on-LAN) | Card 4 (Smart Continuity & OTP Mirror)
    const bottomRow = el("div", "remote-grid");
    bottomRow.appendChild(wolCard);
    this.continuitySlot = el("div", "hud-continuity-slot");
    bottomRow.appendChild(this.continuitySlot);
    this.element.appendChild(bottomRow);

    this.render();
  }

  setContinuityElement(node: HTMLElement): void {
    this.continuitySlot.replaceChildren(node);
  }

  setSnapshot(snapshot: HudSnapshot): void {
    this.snapshot = snapshot;
    this.render();
  }

  setPeers(peers: PeerSessionView[]): void {
    this.peers = peers;
    this.renderWol();
  }

  private render(): void {
    const { telemetry, audioOutputs, peerBatteries } = this.snapshot;

    const firstBat = peerBatteries[0] ?? null;
    if (firstBat) {
      this.batteryPill.style.display = "inline-flex";
      this.batteryPill.className = `status-pill ${firstBat.isLowBattery ? "warning" : "success"} mono`;
      this.batteryPill.textContent = firstBat.isLowBattery
        ? `${firstBat.deviceName} · ${firstBat.percent}% Low`
        : `${firstBat.deviceName} · ${firstBat.percent}%${firstBat.isCharging ? " ⚡" : ""}`;
    } else {
      this.batteryPill.style.display = "none";
    }

    const ramFrac =
      telemetry.ramTotalMb > 0 ? telemetry.ramUsedMb / telemetry.ramTotalMb : 0;
    const ramVal =
      telemetry.ramTotalMb > 0
        ? `${(telemetry.ramUsedMb / 1024).toFixed(1)}G`
        : "—";
    const ramCap =
      telemetry.ramTotalMb > 0
        ? `RAM · ${Math.round(telemetry.ramTotalMb / 1024)} GB`
        : "RAM";
    const diskFrac =
      telemetry.diskTotalGb > 0
        ? telemetry.diskFreeGb / telemetry.diskTotalGb
        : 0;
    const diskVal = telemetry.diskTotalGb > 0 ? `${telemetry.diskFreeGb}G` : "—";

    this.gaugesRow.replaceChildren(
      buildGauge(
        telemetry.cpuPercent / 100,
        `${telemetry.cpuPercent}%`,
        "CPU Load",
        "#34D399",
      ),
      buildGauge(ramFrac, ramVal, ramCap, "#22D3EE"),
      buildGauge(diskFrac, diskVal, "Disk Free", "#2DD4BF"),
    );

    this.hostLabelEl.textContent = telemetry.hostLabel || "Local Host";
    this.uptimeEl.textContent = `Uptime ${formatUptime(telemetry.uptimeSec)}`;

    this.renderAudio(audioOutputs);
    this.renderWol();
  }

  private renderAudio(outputs: AudioOutputDevice[]): void {
    if (outputs.length === 0) {
      this.audioGrid.replaceChildren(
        el(
          "div",
          "hud-empty",
          "No active Windows audio outputs detected.",
        ),
      );
      return;
    }

    const tiles = outputs.map((ep) => {
      const split = splitEndpointName(ep.name);
      const tile = el(
        "button",
        `hud-audio-tile${ep.isDefault ? " active" : ""}`,
      );
      tile.type = "button";
      tile.disabled = this.busyAudioId === ep.id;
      tile.addEventListener("click", () => {
        this.busyAudioId = ep.id;
        this.renderAudio(this.snapshot.audioOutputs);
        void this.cb.onSwitchAudio(ep.id, ep.name).finally(() => {
          this.busyAudioId = null;
          this.renderAudio(this.snapshot.audioOutputs);
        });
      });

      const top = el("div", "hud-audio-top");
      top.appendChild(
        el("span", "hud-audio-icon", categoryGlyph(ep.category)),
      );
      if (ep.isDefault) {
        top.appendChild(el("span", "hud-audio-dot"));
      }
      tile.appendChild(top);
      tile.appendChild(el("div", "hud-audio-title", split.title));
      tile.appendChild(
        el(
          "div",
          `hud-audio-sub${ep.isDefault ? " active" : ""}`,
          ep.isDefault ? "Active" : split.subtitle || "Output",
        ),
      );
      return tile;
    });
    this.audioGrid.replaceChildren(...tiles);
  }

  private renderWol(): void {
    const offlineWol = this.peers.filter(
      (p) =>
        p.status !== "connected" &&
        Boolean(p.device.macAddress && p.device.macAddress.trim().length > 0),
    );
    if (offlineWol.length === 0) {
      this.wolList.replaceChildren(
        el(
          "div",
          "hud-empty",
          "No offline paired PCs with saved MAC address. Use Wake by MAC to send a magic packet directly.",
        ),
      );
      return;
    }

    const rows = offlineWol.slice(0, 4).map((p) => {
      const row = el("div", "hud-wol-row");
      const info = el("div", "hud-wol-info");
      info.appendChild(
        el("div", "hud-wol-name", `${p.device.deviceName} · Offline`),
      );
      info.appendChild(
        el("div", "hud-wol-mac mono", `MAC ${p.device.macAddress ?? ""}`),
      );
      const btn = el("button", "btn btn-sm btn-pearl", "Send Magic Packet");
      btn.type = "button";
      btn.addEventListener("click", () => {
        if (!p.device.macAddress) return;
        void this.cb.onWakeDevice(
          p.device.deviceName,
          p.device.macAddress,
          p.device.lastKnownHost,
        );
      });
      row.appendChild(info);
      row.appendChild(btn);
      return row;
    });
    this.wolList.replaceChildren(...rows);
  }

  private closeModal(): void {
    if (this.modalEl) {
      this.modalEl.remove();
      this.modalEl = null;
    }
  }

  private openManualWakeModal(): void {
    this.closeModal();
    const backdrop = el("div", "modal-backdrop");
    const card = el("div", "modal-card glass-panel");
    card.appendChild(el("h3", undefined, "Wake PC by MAC"));
    card.appendChild(
      el("p", undefined, "Enter the target PC name and MAC address."),
    );

    const nameInput = el("input", "remote-modal-input");
    nameInput.type = "text";
    nameInput.value = "Target PC";
    nameInput.placeholder = "PC Name";
    card.appendChild(nameInput);

    const macInput = el("input", "remote-modal-input mono");
    macInput.type = "text";
    macInput.placeholder = "A4:BB:6D:11:22:33";
    card.appendChild(macInput);

    const errorEl = el("div", "hud-modal-error");
    errorEl.style.display = "none";
    card.appendChild(errorEl);

    const actions = el("div", "modal-actions");
    const cancelBtn = el("button", "btn btn-sm", "Cancel");
    cancelBtn.type = "button";
    cancelBtn.addEventListener("click", () => this.closeModal());

    const sendBtn = el("button", "btn btn-sm btn-pearl", "Send Magic Packet");
    sendBtn.type = "button";
    sendBtn.addEventListener("click", () => {
      const cleaned = macInput.value.trim().replace(/[:-]/g, "");
      if (
        !/^[0-9a-fA-F]{12}$/.test(cleaned) ||
        cleaned.toUpperCase() === "000000000000" ||
        cleaned.toUpperCase() === "FFFFFFFFFFFF"
      ) {
        errorEl.textContent = "Enter a valid MAC (e.g. A4:BB:6D:11:22:33).";
        errorEl.style.display = "block";
        return;
      }
      const name = nameInput.value.trim() || "Target PC";
      const mac = macInput.value.trim();
      this.closeModal();
      void this.cb.onWakeDevice(name, mac, null);
    });
    actions.appendChild(cancelBtn);
    actions.appendChild(sendBtn);
    card.appendChild(actions);

    backdrop.appendChild(card);
    backdrop.addEventListener("click", (e) => {
      if (e.target === backdrop) this.closeModal();
    });
    this.modalEl = backdrop;
    document.body.appendChild(backdrop);
    macInput.focus();
  }
}
