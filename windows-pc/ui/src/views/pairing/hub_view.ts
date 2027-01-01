import type {
  DiscoveredPeer,
  HubSnapshot,
  PairingSessionView,
  PeerSessionView,
} from "../../ipc/tauri_bridge";

export type HubMode = "signal" | "clipboard" | "drop" | "remote" | "mesh";

export interface HubViewCallbacks {
  onOpenPairing: () => void;
  onClosePairing: () => void;
  onRegeneratePairing: () => void;
  onScanLan: () => void;
  onUnpairDevice: (deviceId: string) => void;
  onSelectActiveTarget: (deviceId: string) => void;
  onToggleAutostart: (enabled: boolean) => void;
  onQuit: () => void;
  onUpcomingMode: (label: string) => void;
  onRetry: () => void;
}

const SVG_NS = "http://www.w3.org/2000/svg";
const HUB_SIZE = 96;
const CARD_HEIGHT = 114;
const CARD_GAP = 16;
const PLATE_WIDTH = 344;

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

function clamp(value: number, min: number, max: number): number {
  return Math.max(min, Math.min(max, value));
}

function formatCountdown(remainingMs: number): string {
  const totalSec = Math.max(0, Math.floor(remainingMs / 1000));
  const mins = String(Math.floor(totalSec / 60)).padStart(2, "0");
  const secs = String(totalSec % 60).padStart(2, "0");
  return `${mins}:${secs}`;
}

function buildLogoSvg(): SVGSVGElement {
  const svg = svgEl("svg", { viewBox: "0 0 24 24", width: 18, height: 18 });
  svg.appendChild(
    svgEl("circle", {
      cx: 12,
      cy: 12,
      r: 8.5,
      fill: "none",
      stroke: "rgba(245,247,250,0.78)",
      "stroke-width": 1.6,
    }),
  );
  svg.appendChild(
    svgEl("circle", {
      cx: 12,
      cy: 12,
      r: 4.8,
      fill: "none",
      stroke: "rgba(245,247,250,0.55)",
      "stroke-width": 1.4,
    }),
  );
  svg.appendChild(
    svgEl("circle", { cx: 12, cy: 12, r: 2.1, fill: "#34D399" }),
  );
  return svg;
}

function buildDesktopIconSvg(): SVGSVGElement {
  const svg = svgEl("svg", {
    viewBox: "0 0 24 24",
    width: 38,
    height: 38,
    fill: "none",
    stroke: "#F5F7FA",
    "stroke-width": 1.6,
    "stroke-linecap": "round",
    "stroke-linejoin": "round",
  });
  svg.appendChild(svgEl("rect", { x: 2.5, y: 3.5, width: 19, height: 13, rx: 2.2 }));
  svg.appendChild(svgEl("path", { d: "M8 20.5h8" }));
  svg.appendChild(svgEl("path", { d: "M12 16.5v4" }));
  return svg;
}

function buildPlatformIconSvg(platform: string): SVGSVGElement {
  const isAndroid = platform.toLowerCase() === "android";
  const svg = svgEl("svg", {
    viewBox: "0 0 24 24",
    width: 19,
    height: 19,
    fill: "none",
    stroke: "currentColor",
    "stroke-width": 1.8,
    "stroke-linecap": "round",
    "stroke-linejoin": "round",
  });
  if (isAndroid) {
    svg.appendChild(svgEl("rect", { x: 6, y: 2.5, width: 12, height: 19, rx: 2.5 }));
    svg.appendChild(svgEl("path", { d: "M10.5 18.2h3" }));
  } else {
    svg.appendChild(svgEl("rect", { x: 3, y: 4, width: 18, height: 12.5, rx: 2 }));
    svg.appendChild(svgEl("path", { d: "M8.5 20h7" }));
    svg.appendChild(svgEl("path", { d: "M12 16.5V20" }));
  }
  return svg;
}

function buildSignalBarsSvg(activeBars = 4): SVGSVGElement {
  const svg = svgEl("svg", { viewBox: "0 0 12 9", width: 12, height: 9 });
  const heights = [3, 5, 7, 9];
  heights.forEach((h, idx) => {
    svg.appendChild(
      svgEl("rect", {
        x: idx * 3.1,
        y: 9 - h,
        width: 2,
        height: h,
        rx: 0.8,
        fill: idx < activeBars ? "#34D399" : "rgba(255,255,255,0.18)",
      }),
    );
  });
  return svg;
}

function buildCloseIconSvg(): SVGSVGElement {
  const svg = svgEl("svg", {
    viewBox: "0 0 24 24",
    width: 17,
    height: 17,
    fill: "none",
    stroke: "currentColor",
    "stroke-width": 2,
    "stroke-linecap": "round",
  });
  svg.appendChild(svgEl("path", { d: "M6 6l12 12M18 6L6 18" }));
  return svg;
}

function buildRefreshIconSvg(): SVGSVGElement {
  const svg = svgEl("svg", {
    viewBox: "0 0 24 24",
    width: 16,
    height: 16,
    fill: "none",
    stroke: "currentColor",
    "stroke-width": 1.9,
    "stroke-linecap": "round",
    "stroke-linejoin": "round",
  });
  svg.appendChild(
    svgEl("path", {
      d: "M20 11a8 8 0 1 0 2 5.3M20 4v7h-7",
    }),
  );
  return svg;
}

function buildPowerIconSvg(): SVGSVGElement {
  const svg = svgEl("svg", {
    viewBox: "0 0 24 24",
    width: 15,
    height: 15,
    fill: "none",
    stroke: "currentColor",
    "stroke-width": 2,
    "stroke-linecap": "round",
  });
  svg.appendChild(svgEl("path", { d: "M12 3v8" }));
  svg.appendChild(svgEl("path", { d: "M7.05 6.05a7 7 0 1 0 9.9 0" }));
  return svg;
}

function buildLockIconSvg(): SVGSVGElement {
  const svg = svgEl("svg", {
    viewBox: "0 0 24 24",
    width: 12,
    height: 12,
    fill: "none",
    stroke: "#34D399",
    "stroke-width": 2,
    "stroke-linecap": "round",
    "stroke-linejoin": "round",
  });
  svg.appendChild(svgEl("rect", { x: 4, y: 11, width: 16, height: 10, rx: 2 }));
  svg.appendChild(svgEl("path", { d: "M8 11V7a4 4 0 0 1 8 0v4" }));
  return svg;
}

function buildStatusPill(
  label: string,
  variant: "success" | "beacon" | "warning" | "danger" | "muted",
  opts: { dot?: boolean; mono?: boolean; leading?: SVGSVGElement } = {},
): HTMLSpanElement {
  const pill = el("span", `status-pill ${variant}`);
  if (opts.leading) {
    pill.appendChild(opts.leading);
  } else if (opts.dot !== false) {
    pill.appendChild(el("span", "status-dot"));
  }
  const text = el("span", opts.mono ? "mono" : undefined, label);
  pill.appendChild(text);
  return pill;
}

function buildHubOrbSvg(isLive: boolean): SVGSVGElement {
  const svg = svgEl("svg", {
    viewBox: "0 0 248 248",
    class: "hub-orb-svg",
  });
  const cx = 124;
  const cy = 124;
  const outerR = 122;
  const tickOuter = outerR * 0.86;
  const innerRing = (HUB_SIZE / 2 + tickOuter) / 2 + 4;
  const haloRing = HUB_SIZE / 2 + 9;

  if (isLive) {
    const defs = svgEl("defs");
    const grad = svgEl("linearGradient", {
      id: "lanbeam-sweep-grad",
      x1: "0%",
      y1: "0%",
      x2: "100%",
      y2: "100%",
    });
    grad.appendChild(
      svgEl("stop", { offset: "0%", "stop-color": "#34D399", "stop-opacity": 0.22 }),
    );
    grad.appendChild(
      svgEl("stop", { offset: "65%", "stop-color": "#2DD4BF", "stop-opacity": 0.06 }),
    );
    grad.appendChild(
      svgEl("stop", { offset: "100%", "stop-color": "#34D399", "stop-opacity": 0 }),
    );
    defs.appendChild(grad);
    svg.appendChild(defs);

    const sweepPath = svgEl("path", {
      d: `M ${cx} ${cy} L ${cx + tickOuter * Math.cos(-Math.PI / 4)} ${cy + tickOuter * Math.sin(-Math.PI / 4)} A ${tickOuter} ${tickOuter} 0 0 1 ${cx + tickOuter * Math.cos(Math.PI / 12)} ${cy + tickOuter * Math.sin(Math.PI / 12)} Z`,
      fill: "url(#lanbeam-sweep-grad)",
      class: "hub-radar-sweep",
    });
    svg.appendChild(sweepPath);
  }

  svg.appendChild(
    svgEl("circle", {
      cx,
      cy,
      r: outerR,
      fill: "none",
      stroke: "rgba(255,255,255,0.06)",
      "stroke-width": 1,
    }),
  );
  svg.appendChild(
    svgEl("circle", {
      cx,
      cy,
      r: innerRing,
      fill: "none",
      stroke: "rgba(255,255,255,0.06)",
      "stroke-width": 1,
    }),
  );
  svg.appendChild(
    svgEl("circle", {
      cx,
      cy,
      r: haloRing,
      fill: "none",
      stroke: isLive ? "rgba(52,211,153,0.34)" : "rgba(255,255,255,0.12)",
      "stroke-width": 1,
    }),
  );

  for (let i = 0; i < 60; i++) {
    const angle = (i * 2 * Math.PI) / 60;
    const isMajor = i % 5 === 0;
    const len = isMajor ? 7 : 3.5;
    const x1 = cx + Math.cos(angle) * (tickOuter - len);
    const y1 = cy + Math.sin(angle) * (tickOuter - len);
    const x2 = cx + Math.cos(angle) * tickOuter;
    const y2 = cy + Math.sin(angle) * tickOuter;
    svg.appendChild(
      svgEl("line", {
        x1: x1.toFixed(2),
        y1: y1.toFixed(2),
        x2: x2.toFixed(2),
        y2: y2.toFixed(2),
        stroke: isMajor
          ? isLive
            ? "rgba(52,211,153,0.38)"
            : "rgba(255,255,255,0.16)"
          : "rgba(255,255,255,0.10)",
        "stroke-width": 1,
        "stroke-linecap": "round",
      }),
    );
  }
  return svg;
}

function bezierPoint(
  p0: { x: number; y: number },
  p3: { x: number; y: number },
  t: number,
): { x: number; y: number } {
  const dx = (p3.x - p0.x) * 0.48;
  const p1 = { x: p0.x + dx, y: p0.y };
  const p2 = { x: p3.x - dx, y: p3.y };
  const u = 1 - t;
  return {
    x:
      u * u * u * p0.x +
      3 * u * u * t * p1.x +
      3 * u * t * t * p2.x +
      t * t * t * p3.x,
    y:
      u * u * u * p0.y +
      3 * u * u * t * p1.y +
      3 * u * t * t * p2.y +
      t * t * t * p3.y,
  };
}

export class HubView {
  private readonly root: HTMLElement;
  private readonly cb: HubViewCallbacks;

  private readonly versionPill: HTMLElement;
  private readonly topHostChip: HTMLSpanElement;
  private readonly topExtraIp: HTMLSpanElement;
  private readonly topStatusSlot: HTMLDivElement;
  private readonly stageHost: HTMLElement;
  private readonly autostartBtn: HTMLButtonElement;
  private readonly autostartDot: HTMLSpanElement;
  private readonly autostartLabel: HTMLSpanElement;

  private snapshot: HubSnapshot | null = null;
  private showPairingPlate = true;
  private activeMode: HubMode = "signal";
  private clipboardMount: HTMLElement | null = null;
  private transferMount: HTMLElement | null = null;
  private remoteMount: HTMLElement | null = null;
  private meshMount: HTMLElement | null = null;
  private readonly modeButtons = new Map<HubMode, HTMLButtonElement>();
  private loading = true;
  private errorMessage: string | null = null;
  private busyDeviceId: string | null = null;
  private pendingUnpairDevice: { id: string; name: string } | null = null;

  private countdownTimer: number | null = null;
  private toastTimer: number | null = null;
  private toastEl: HTMLDivElement | null = null;
  private modalEl: HTMLDivElement | null = null;
  private lastCountdownFill: HTMLDivElement | null = null;
  private lastCountdownText: HTMLSpanElement | null = null;
  private lastQrSurface: HTMLDivElement | null = null;
  private lastQrCorners: HTMLSpanElement[] = [];
  private readonly onResize = (): void => this.renderStage();

  constructor(root: HTMLElement, callbacks: HubViewCallbacks) {
    this.root = root;
    this.cb = callbacks;

    this.root.appendChild(el("div", "studio-backdrop"));

    // Whisper Top Bar
    const topBar = el("header", "top-bar");
    const brand = el("div", "brand-group");
    const logo = el("div", "brand-logo");
    logo.appendChild(buildLogoSvg());
    brand.appendChild(logo);
    brand.appendChild(el("span", "brand-name", "LanBeam"));
    this.versionPill = buildStatusPill("v1.0.0", "muted", { dot: false, mono: true });
    brand.appendChild(this.versionPill);
    topBar.appendChild(brand);

    const hostWrap = el("div", "host-chip");
    this.topHostChip = el("span", "host-chip-text mono", "Initializing LanBeam…");
    this.topExtraIp = el("span", "extra-ip-badge mono");
    this.topExtraIp.style.display = "none";
    hostWrap.appendChild(this.topHostChip);
    hostWrap.appendChild(this.topExtraIp);
    topBar.appendChild(hostWrap);

    this.topStatusSlot = el("div", "top-right");
    this.topStatusSlot.appendChild(buildStatusPill("Starting…", "warning"));
    topBar.appendChild(this.topStatusSlot);
    this.root.appendChild(topBar);

    // Main Spatial Stage
    this.stageHost = el("main", "stage-host");
    this.root.appendChild(this.stageHost);

    // Floating Bottom Dock
    const dockWrap = el("footer", "bottom-dock-wrap");
    const dock = el("div", "bottom-dock glass-panel");

    const dockLeft = el("div", "dock-group");
    dockLeft.appendChild(buildStatusPill("In System Tray", "success"));
    this.autostartBtn = el("button", "status-pill muted autostart-toggle") as HTMLButtonElement;
    this.autostartBtn.type = "button";
    this.autostartBtn.title = "Launch LanBeam minimized to tray on Windows sign-in";
    this.autostartDot = el("span", "status-dot");
    this.autostartLabel = el("span", undefined, "Auto-Start: Off");
    this.autostartBtn.appendChild(this.autostartDot);
    this.autostartBtn.appendChild(this.autostartLabel);
    this.autostartBtn.addEventListener("click", () => {
      const next = !(this.snapshot?.autostartEnabled ?? false);
      this.cb.onToggleAutostart(next);
    });
    dockLeft.appendChild(this.autostartBtn);
    const quitBtn = el("button", "btn btn-ghost-danger") as HTMLButtonElement;
    quitBtn.type = "button";
    quitBtn.appendChild(buildPowerIconSvg());
    quitBtn.appendChild(document.createTextNode("Quit LanBeam"));
    quitBtn.addEventListener("click", () => this.cb.onQuit());
    dockLeft.appendChild(quitBtn);
    dock.appendChild(dockLeft);

    const modeRail = el("nav", "mode-rail");
    const modes: Array<{ id?: HubMode; label: string; active?: boolean }> = [
      { id: "signal", label: "Signal", active: true },
      { id: "clipboard", label: "Clipboard" },
      { id: "drop", label: "Drop" },
      { id: "remote", label: "Remote" },
      { id: "mesh", label: "Mesh" },
    ];
    for (const mode of modes) {
      const chip = el(
        "button",
        `mode-chip${mode.active ? " active" : mode.id ? "" : " upcoming"}`,
      ) as HTMLButtonElement;
      chip.type = "button";
      const dot = el("span", "status-dot");
      dot.style.background = "var(--signal)";
      dot.style.display = mode.active ? "inline-block" : "none";
      chip.appendChild(dot);
      chip.appendChild(document.createTextNode(mode.label));
      if (mode.id) {
        const modeId = mode.id;
        this.modeButtons.set(modeId, chip);
        chip.addEventListener("click", () => this.setMode(modeId));
      } else {
        chip.addEventListener("click", () => this.cb.onUpcomingMode(mode.label));
      }
      modeRail.appendChild(chip);
    }
    dock.appendChild(modeRail);

    const dockRight = el("div", "dock-group");
    const scanBtn = el("button", "btn", "Scan LAN") as HTMLButtonElement;
    scanBtn.type = "button";
    scanBtn.addEventListener("click", () => this.cb.onScanLan());
    dockRight.appendChild(scanBtn);

    const pairBtn = el("button", "btn btn-pearl", "+ Pair Device") as HTMLButtonElement;
    pairBtn.type = "button";
    pairBtn.addEventListener("click", () => {
      this.activeMode = "signal";
      this.syncModeChips();
      this.showPairingPlate = true;
      this.cb.onOpenPairing();
      this.render();
    });
    dockRight.appendChild(pairBtn);
    dock.appendChild(dockRight);

    dockWrap.appendChild(dock);
    this.root.appendChild(dockWrap);

    window.addEventListener("resize", this.onResize);
    this.countdownTimer = window.setInterval(() => this.tickCountdown(), 500);
    this.render();
  }

  setLoading(loading: boolean): void {
    this.loading = loading;
    this.render();
  }

  setError(message: string | null): void {
    this.errorMessage = message;
    this.render();
  }

  setSnapshot(snapshot: HubSnapshot): void {
    this.snapshot = snapshot;
    this.loading = false;
    this.errorMessage = null;
    this.render();
  }

  setAppVersion(version: string): void {
    const normalized = version.trim();
    if (!normalized) return;
    this.versionPill.textContent = normalized.startsWith("v") ? normalized : `v${normalized}`;
  }

  setBusyDevice(deviceId: string | null): void {
    this.busyDeviceId = deviceId;
    this.renderStage();
  }

  setPairingPlateVisible(visible: boolean): void {
    this.showPairingPlate = visible;
    this.renderStage();
  }

  setClipboardElement(element: HTMLElement): void {
    this.clipboardMount = element;
    if (this.activeMode === "clipboard") {
      this.renderStage();
    }
  }

  setTransferElement(element: HTMLElement): void {
    this.transferMount = element;
    if (this.activeMode === "drop") {
      this.renderStage();
    }
  }

  setRemoteElement(element: HTMLElement): void {
    this.remoteMount = element;
    if (this.activeMode === "remote") {
      this.renderStage();
    }
  }

  setMeshElement(element: HTMLElement): void {
    this.meshMount = element;
    if (this.activeMode === "mesh") {
      this.renderStage();
    }
  }

  setMode(mode: HubMode): void {
    this.activeMode = mode;
    this.syncModeChips();
    this.renderStage();
  }

  private syncModeChips(): void {
    for (const [id, btn] of this.modeButtons.entries()) {
      const isActive = id === this.activeMode;
      btn.classList.toggle("active", isActive);
      const dot = btn.querySelector(".status-dot") as HTMLElement | null;
      if (dot) {
        dot.style.display = isActive ? "inline-block" : "none";
      }
    }
  }

  showToast(message: string, isError = false): void {
    if (this.toastTimer !== null) {
      window.clearTimeout(this.toastTimer);
    }
    if (this.toastEl) {
      this.toastEl.remove();
    }
    const toast = el("div", `toast${isError ? " error" : ""}`, message);
    this.toastEl = toast;
    document.body.appendChild(toast);
    this.toastTimer = window.setTimeout(() => {
      toast.remove();
      this.toastEl = null;
      this.toastTimer = null;
    }, 3200);
  }

  dispose(): void {
    window.removeEventListener("resize", this.onResize);
    if (this.countdownTimer !== null) {
      window.clearInterval(this.countdownTimer);
      this.countdownTimer = null;
    }
    if (this.toastTimer !== null) {
      window.clearTimeout(this.toastTimer);
      this.toastTimer = null;
    }
  }

  private render(): void {
    this.renderTopBar();
    this.renderStage();
    this.renderModal();
  }

  private renderTopBar(): void {
    const autostartOn = this.snapshot?.autostartEnabled ?? false;
    this.autostartBtn.className = `status-pill ${autostartOn ? "success" : "muted"} autostart-toggle`;
    this.autostartBtn.setAttribute("aria-pressed", String(autostartOn));
    this.autostartLabel.textContent = autostartOn
      ? "Auto-Start: On · Minimized"
      : "Auto-Start: Off";

    const info = this.snapshot?.localInfo;
    if (!info) {
      this.topHostChip.textContent = "Initializing LanBeam…";
      this.topExtraIp.style.display = "none";
      this.topStatusSlot.replaceChildren(buildStatusPill("Starting…", "warning"));
      return;
    }

    const primaryIp = info.localIpv4s[0] ?? "127.0.0.1";
    this.topHostChip.textContent = `${info.deviceName}  ·  ${primaryIp}:${info.httpsPort}`;
    if (info.localIpv4s.length > 1) {
      this.topExtraIp.style.display = "inline-block";
      this.topExtraIp.textContent = `+${info.localIpv4s.length - 1}`;
      this.topExtraIp.title = info.localIpv4s.slice(1).join("\n");
    } else {
      this.topExtraIp.style.display = "none";
    }

    this.topStatusSlot.replaceChildren(
      info.isServerListening
        ? buildStatusPill("TLS 1.3 · Local Mesh", "success")
        : buildStatusPill("Starting…", "warning"),
    );
  }

  private renderStage(): void {
    if (this.activeMode === "clipboard" && this.clipboardMount) {
      this.stageHost.replaceChildren(this.clipboardMount);
      return;
    }
    if (this.activeMode === "drop" && this.transferMount) {
      this.stageHost.replaceChildren(this.transferMount);
      return;
    }
    if (this.activeMode === "remote" && this.remoteMount) {
      this.stageHost.replaceChildren(this.remoteMount);
      return;
    }
    if (this.activeMode === "mesh" && this.meshMount) {
      this.stageHost.replaceChildren(this.meshMount);
      return;
    }

    this.lastCountdownFill = null;
    this.lastCountdownText = null;
    this.lastQrSurface = null;
    this.lastQrCorners = [];

    if (this.loading) {
      const box = el("div", "center-state");
      box.appendChild(el("div", "spinner"));
      box.appendChild(el("div", undefined, "Starting TLS 1.3 Local Mesh…"));
      this.stageHost.replaceChildren(box);
      return;
    }

    if (this.errorMessage) {
      const box = el("div", "center-state");
      box.appendChild(el("div", undefined, this.errorMessage));
      const retryBtn = el("button", "btn btn-pearl", "Retry") as HTMLButtonElement;
      retryBtn.type = "button";
      retryBtn.addEventListener("click", () => this.cb.onRetry());
      box.appendChild(retryBtn);
      this.stageHost.replaceChildren(box);
      return;
    }

    const snap = this.snapshot;
    if (!snap || !snap.localInfo) {
      this.stageHost.replaceChildren();
      return;
    }

    const nearbyUnpaired = snap.discoveredPeers.filter((p) => !p.isPaired);
    const width = this.stageHost.clientWidth || window.innerWidth;
    const height = this.stageHost.clientHeight || Math.max(520, window.innerHeight - 158);
    const minWide = this.showPairingPlate ? 1160 : 860;

    if (width < minWide) {
      this.renderCompactStage(snap, nearbyUnpaired);
    } else {
      this.renderWideStage(snap, nearbyUnpaired, width, height);
    }
    this.tickCountdown();
  }

  private renderWideStage(
    snap: HubSnapshot,
    nearbyPeers: DiscoveredPeer[],
    stageW: number,
    stageH: number,
  ): void {
    const info = snap.localInfo!;
    const canvas = el("div", "stage-wide");
    const rightReserve = this.showPairingPlate ? PLATE_WIDTH + 48 : 28;
    const fieldW = stageW - rightReserve;

    const hubX = clamp(fieldW * 0.22, 150, 260);
    const hubY = stageH * 0.46;
    const hubRight = { x: hubX + HUB_SIZE / 2, y: hubY };

    const minCardsLeft = hubX + 200;
    const maxCardsLeft = fieldW - 320;
    const cardsLeft =
      maxCardsLeft >= minCardsLeft
        ? clamp(fieldW * 0.56, minCardsLeft, maxCardsLeft)
        : minCardsLeft;
    const cardWidth = clamp(fieldW - cardsLeft - 28, 240, 380);

    const pairedItems = snap.peerSessions.slice(0, 4);
    const remainingSlots = Math.max(0, 4 - pairedItems.length);
    const nearbyItems = nearbyPeers.slice(0, remainingSlots);
    const totalCount = pairedItems.length + nearbyItems.length;
    const totalHeight =
      totalCount > 0 ? totalCount * CARD_HEIGHT + (totalCount - 1) * CARD_GAP : 0;
    const topStart = hubY - totalHeight / 2;

    // 1. Fiber-optic SVG beams layer
    const beamsSvg = svgEl("svg", {
      class: "beams-layer",
      viewBox: `0 0 ${stageW} ${stageH}`,
      preserveAspectRatio: "none",
    });
    const cardsFragment = document.createDocumentFragment();
    let latencyAnchor: { x: number; y: number; ms: number } | null = null;
    let idx = 0;

    for (const session of pairedItems) {
      const top = topStart + idx * (CARD_HEIGHT + CARD_GAP);
      const end = { x: cardsLeft, y: top + CARD_HEIGHT / 2 };
      const online = session.status === "connected";
      this.appendBeam(beamsSvg, hubRight, end, online, false);
      if (online && latencyAnchor === null) {
        const pt = bezierPoint(hubRight, end, 0.52);
        latencyAnchor = { x: pt.x, y: pt.y, ms: session.latencyMs ?? 1 };
      }
      const card = this.buildPairedCard(session);
      card.classList.add("positioned");
      card.style.left = `${cardsLeft}px`;
      card.style.top = `${top}px`;
      card.style.width = `${cardWidth}px`;
      cardsFragment.appendChild(card);
      idx++;
    }

    for (const peer of nearbyItems) {
      const top = topStart + idx * (CARD_HEIGHT + CARD_GAP);
      const end = { x: cardsLeft, y: top + CARD_HEIGHT / 2 };
      this.appendBeam(beamsSvg, hubRight, end, false, true);
      const card = this.buildNearbyCard(peer);
      card.classList.add("positioned");
      card.style.left = `${cardsLeft}px`;
      card.style.top = `${top}px`;
      card.style.width = `${cardWidth}px`;
      cardsFragment.appendChild(card);
      idx++;
    }

    if (totalCount > 0) {
      canvas.appendChild(beamsSvg);
    }

    // 2. Dead-center circular Hub Orb
    const orbAnchor = el("div", "hub-orb-anchor");
    orbAnchor.style.left = `${hubX}px`;
    orbAnchor.style.top = `${hubY}px`;
    orbAnchor.appendChild(buildHubOrbSvg(info.isServerListening));
    const disc = el("div", "hub-orb-disc");
    if (info.isServerListening) disc.appendChild(el("span", "hub-orb-led"));
    disc.appendChild(buildDesktopIconSvg());
    orbAnchor.appendChild(disc);
    canvas.appendChild(orbAnchor);

    // 3. Hub labels strictly OUTSIDE below ring box
    const labels = el("div", "hub-labels");
    labels.style.left = `${hubX}px`;
    labels.style.top = `${hubY + HUB_SIZE / 2 + 18}px`;
    labels.appendChild(el("div", "hub-hostname", info.deviceName));
    labels.appendChild(el("div", "hub-subtitle", "HOST HUB"));
    labels.appendChild(
      buildStatusPill(`PORT ${info.httpsPort} · READY`, "success", {
        dot: false,
        mono: true,
      }),
    );
    canvas.appendChild(labels);

    // 4. Latency pill centered on first online beam
    if (latencyAnchor) {
      const pill = buildStatusPill(`${latencyAnchor.ms} ms`, "success", {
        mono: true,
        leading: buildSignalBarsSvg(4),
      });
      pill.classList.add("beam-latency-pill");
      pill.style.left = `${latencyAnchor.x}px`;
      pill.style.top = `${latencyAnchor.y}px`;
      canvas.appendChild(pill);
    }

    // 5. Device cards or calm guidance
    if (totalCount > 0) {
      canvas.appendChild(cardsFragment);
    } else {
      const empty = el("div", "empty-guidance");
      empty.style.left = `${cardsLeft}px`;
      empty.style.top = `${hubY - 58}px`;
      empty.style.width = `${cardWidth}px`;
      empty.appendChild(el("h3", undefined, "Waiting for a device"));
      empty.appendChild(
        el(
          "p",
          undefined,
          "Scan the QR code on the right or enter the 6-digit PIN from LanBeam on Android. Everything stays 100% local.",
        ),
      );
      canvas.appendChild(empty);
    }

    // 6. Dismissible right-edge Floating Hardware Pairing Plate
    if (this.showPairingPlate) {
      const plateWrap = el("div", "pairing-plate-wrap");
      plateWrap.appendChild(this.buildPairingPlate(snap.activeSession));
      canvas.appendChild(plateWrap);
    }

    this.stageHost.replaceChildren(canvas);
  }

  private renderCompactStage(
    snap: HubSnapshot,
    nearbyPeers: DiscoveredPeer[],
  ): void {
    const info = snap.localInfo!;
    const container = el("div", "stage-compact");

    const hubWrap = el("div", "compact-hub-wrap");
    const orbAnchor = el("div", "hub-orb-anchor");
    orbAnchor.style.position = "relative";
    orbAnchor.style.transform = "none";
    orbAnchor.style.width = "210px";
    orbAnchor.style.height = "210px";
    const svg = buildHubOrbSvg(info.isServerListening);
    svg.style.width = "210px";
    svg.style.height = "210px";
    orbAnchor.appendChild(svg);
    const disc = el("div", "hub-orb-disc");
    if (info.isServerListening) disc.appendChild(el("span", "hub-orb-led"));
    disc.appendChild(buildDesktopIconSvg());
    orbAnchor.appendChild(disc);
    hubWrap.appendChild(orbAnchor);
    hubWrap.appendChild(el("div", "hub-hostname", info.deviceName));
    hubWrap.appendChild(
      buildStatusPill(`PORT ${info.httpsPort} · READY`, "success", {
        dot: false,
        mono: true,
      }),
    );
    container.appendChild(hubWrap);

    if (this.showPairingPlate) {
      const plateWrap = el("div", "compact-plate");
      plateWrap.appendChild(this.buildPairingPlate(snap.activeSession));
      container.appendChild(plateWrap);
    }

    const cards = el("div", "compact-cards");
    for (const session of snap.peerSessions) {
      cards.appendChild(this.buildPairedCard(session));
    }
    for (const peer of nearbyPeers) {
      cards.appendChild(this.buildNearbyCard(peer));
    }
    container.appendChild(cards);

    this.stageHost.replaceChildren(container);
  }

  private appendBeam(
    svg: SVGSVGElement,
    start: { x: number; y: number },
    end: { x: number; y: number },
    online: boolean,
    nearby: boolean,
  ): void {
    const dx = (end.x - start.x) * 0.48;
    const d = `M ${start.x.toFixed(1)} ${start.y.toFixed(1)} C ${(start.x + dx).toFixed(1)} ${start.y.toFixed(1)}, ${(end.x - dx).toFixed(1)} ${end.y.toFixed(1)}, ${end.x.toFixed(1)} ${end.y.toFixed(1)}`;

    if (online) {
      svg.appendChild(
        svgEl("path", {
          d,
          fill: "none",
          stroke: "rgba(45,212,191,0.28)",
          "stroke-width": 6,
          "stroke-linecap": "round",
        }),
      );
      svg.appendChild(
        svgEl("path", {
          d,
          fill: "none",
          stroke: "rgba(52,211,153,0.9)",
          "stroke-width": 1.8,
          "stroke-dasharray": "7 5",
          "stroke-linecap": "round",
        }),
      );
      for (const pt of [start, end]) {
        svg.appendChild(
          svgEl("circle", { cx: pt.x, cy: pt.y, r: 6, fill: "rgba(52,211,153,0.3)" }),
        );
        svg.appendChild(svgEl("circle", { cx: pt.x, cy: pt.y, r: 3.2, fill: "#34D399" }));
        svg.appendChild(svgEl("circle", { cx: pt.x, cy: pt.y, r: 1.3, fill: "#F5F7FA" }));
      }
    } else {
      const color = nearby ? "rgba(56,189,248,0.48)" : "rgba(255,255,255,0.22)";
      svg.appendChild(
        svgEl("path", {
          d,
          fill: "none",
          stroke: color,
          "stroke-width": 1.2,
          "stroke-dasharray": "3 6",
          "stroke-linecap": "round",
        }),
      );
      for (const pt of [start, end]) {
        svg.appendChild(svgEl("circle", { cx: pt.x, cy: pt.y, r: 2.4, fill: color }));
      }
    }
  }

  private buildPairedCard(session: PeerSessionView): HTMLDivElement {
    const online = session.status === "connected";
    const card = el("div", `device-card glass-panel${online ? " online" : ""}`);
    card.addEventListener("click", () => {
      this.cb.onSelectActiveTarget(session.device.deviceId);
    });

    const top = el("div", "device-card-top");
    const sq = el("div", `device-squircle${online ? " online" : ""}`);
    sq.appendChild(buildPlatformIconSvg(session.device.platform));
    top.appendChild(sq);

    const meta = el("div", "device-meta");
    meta.appendChild(el("div", "device-name", session.device.deviceName));
    meta.appendChild(el("div", "device-ip mono", session.device.lastKnownHost));
    top.appendChild(meta);

    const badge = (() => {
      switch (session.status) {
        case "connected":
          return buildStatusPill("Connected", "success", {
            leading: buildSignalBarsSvg(4),
          });
        case "connecting":
          return buildStatusPill("Connecting", "beacon");
        case "reconnecting":
          return buildStatusPill("Reconnecting", "warning");
        case "unauthorized":
          return buildStatusPill("Revoked", "danger");
        default:
          return buildStatusPill("Offline", "muted");
      }
    })();
    top.appendChild(badge);
    card.appendChild(top);

    const bottom = el("div", "device-card-bottom");
    bottom.appendChild(
      el("span", "device-fp mono", `FP ${session.device.shortFingerprint}`),
    );

    const unpairBtn = el("button", "btn btn-ghost-danger btn-sm") as HTMLButtonElement;
    unpairBtn.type = "button";
    unpairBtn.textContent =
      this.busyDeviceId === session.device.deviceId ? "Removing…" : "Unpair";
    unpairBtn.disabled = this.busyDeviceId === session.device.deviceId;
    unpairBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      this.pendingUnpairDevice = {
        id: session.device.deviceId,
        name: session.device.deviceName,
      };
      this.renderModal();
    });
    bottom.appendChild(unpairBtn);
    card.appendChild(bottom);
    return card;
  }

  private buildNearbyCard(peer: DiscoveredPeer): HTMLDivElement {
    const card = el("div", "device-card glass-panel");
    const top = el("div", "device-card-top");
    const sq = el("div", "device-squircle nearby");
    sq.appendChild(buildPlatformIconSvg(peer.platform));
    top.appendChild(sq);

    const meta = el("div", "device-meta");
    meta.appendChild(el("div", "device-name", peer.deviceName));
    meta.appendChild(el("div", "device-ip mono", peer.host));
    top.appendChild(meta);
    top.appendChild(buildStatusPill("Nearby", "beacon"));
    card.appendChild(top);

    const bottom = el("div", "device-card-bottom");
    bottom.appendChild(el("span", "device-fp", "LAN Beacon Ready"));
    const pairBtn = el("button", "btn btn-sm", "Pair") as HTMLButtonElement;
    pairBtn.type = "button";
    pairBtn.addEventListener("click", () => {
      this.showPairingPlate = true;
      this.cb.onOpenPairing();
      this.render();
    });
    bottom.appendChild(pairBtn);
    card.appendChild(bottom);
    return card;
  }

  private buildPairingPlate(session: PairingSessionView | null): HTMLElement {
    const plate = el("section", "pairing-plate glass-panel");

    const header = el("div", "plate-header");
    const titles = el("div");
    titles.appendChild(el("h2", "plate-title", "Pair a Device"));
    titles.appendChild(
      el("p", "plate-subtitle", "Scan QR or enter 6-digit LAN PIN"),
    );
    header.appendChild(titles);

    const closeBtn = el("button", "icon-btn") as HTMLButtonElement;
    closeBtn.type = "button";
    closeBtn.title = "Close pairing plate";
    closeBtn.appendChild(buildCloseIconSvg());
    closeBtn.addEventListener("click", () => {
      this.showPairingPlate = false;
      this.cb.onClosePairing();
      this.renderStage();
    });
    header.appendChild(closeBtn);
    plate.appendChild(header);

    if (!session) {
      const empty = el("div", "qr-empty");
      empty.appendChild(el("span", undefined, "No active pairing code"));
      plate.appendChild(empty);

      const genBtn = el("button", "btn btn-pearl btn-block") as HTMLButtonElement;
      genBtn.type = "button";
      genBtn.appendChild(buildRefreshIconSvg());
      genBtn.appendChild(document.createTextNode("Generate Code"));
      genBtn.addEventListener("click", () => this.cb.onRegeneratePairing());
      plate.appendChild(genBtn);
      return plate;
    }

    // Recessed corner-bracketed QR well
    const qrBay = el("div", "qr-bay");
    const qrFrame = el("div", "qr-frame");
    this.lastQrCorners = ["tl", "tr", "bl", "br"].map((pos) => {
      const corner = el("span", `qr-corner ${pos}`);
      qrFrame.appendChild(corner);
      return corner;
    });

    const qrSurface = el("div", "qr-surface");
    const parsedDoc = new DOMParser().parseFromString(
      session.qrSvg,
      "image/svg+xml",
    );
    const svgRoot = parsedDoc.documentElement;
    if (svgRoot.tagName.toLowerCase() === "svg") {
      qrSurface.replaceChildren(document.importNode(svgRoot, true));
    }
    this.lastQrSurface = qrSurface;
    qrFrame.appendChild(qrSurface);
    qrBay.appendChild(qrFrame);
    plate.appendChild(qrBay);

    // Countdown bar with glowing tip dot
    const countdownRow = el("div", "countdown-row");
    const track = el("div", "countdown-track");
    const fill = el("div", "countdown-fill");
    fill.appendChild(el("span", "countdown-tip"));
    track.appendChild(fill);
    countdownRow.appendChild(track);
    const cdText = el("span", "countdown-text mono", "02:00");
    countdownRow.appendChild(cdText);
    this.lastCountdownFill = fill;
    this.lastCountdownText = cdText;
    plate.appendChild(countdownRow);

    // 6 sculpted 3D-lit beveled keycap PIN tiles
    const pinRow = el("div", "pin-row");
    const digits = session.pin.padEnd(6, "0").slice(0, 6);
    for (let i = 0; i < 6; i++) {
      if (i === 3) {
        pinRow.appendChild(el("span", "pin-sep", "·"));
      }
      pinRow.appendChild(el("div", "keycap-digit mono", digits[i]));
    }
    plate.appendChild(pinRow);

    // Attempts + Pinned TLS badge
    const metaRow = el("div", "plate-meta-row");
    const attempts = el(
      "span",
      `attempts-text mono${session.failedAttempts > 0 || session.isLocked ? " danger" : ""}`,
      `${session.failedAttempts}/${session.maxAttempts} attempts`,
    );
    metaRow.appendChild(attempts);
    metaRow.appendChild(
      buildStatusPill("Pinned TLS", "muted", { leading: buildLockIconSvg() }),
    );
    plate.appendChild(metaRow);

    // Regenerate button
    const regenBtn = el("button", "btn btn-block") as HTMLButtonElement;
    regenBtn.type = "button";
    regenBtn.appendChild(buildRefreshIconSvg());
    regenBtn.appendChild(document.createTextNode("Regenerate"));
    regenBtn.addEventListener("click", () => this.cb.onRegeneratePairing());
    plate.appendChild(regenBtn);

    return plate;
  }

  private tickCountdown(): void {
    const session = this.snapshot?.activeSession;
    const fill = this.lastCountdownFill;
    const text = this.lastCountdownText;
    if (!session || !fill || !text) return;

    const remainingMs = Math.max(0, session.expiresAtMs - Date.now());
    const expired = remainingMs === 0;
    const locked = session.isLocked || expired;
    const warning = !locked && remainingMs < 30_000;
    const pct = locked
      ? 0
      : clamp(
          (remainingMs / Math.max(1, session.ttlSeconds * 1000)) * 100,
          0,
          100,
        );

    fill.style.width = `${pct.toFixed(1)}%`;
    fill.className = `countdown-fill${locked ? " locked" : warning ? " warning" : ""}`;
    text.textContent = locked
      ? session.isLocked
        ? "Locked"
        : "Expired"
      : formatCountdown(remainingMs);
    text.className = `countdown-text mono${locked ? " locked" : warning ? " warning" : ""}`;

    if (this.lastQrSurface) {
      this.lastQrSurface.classList.toggle("dimmed", locked);
    }
    for (const corner of this.lastQrCorners) {
      corner.classList.toggle("locked", locked);
    }
  }

  private renderModal(): void {
    if (this.modalEl) {
      this.modalEl.remove();
      this.modalEl = null;
    }
    const pending = this.pendingUnpairDevice;
    if (!pending) return;

    const backdrop = el("div", "modal-backdrop");
    const card = el("div", "modal-card glass-panel");
    card.appendChild(el("h3", undefined, `Unpair ${pending.name}?`));
    card.appendChild(
      el(
        "p",
        undefined,
        "This device will be disconnected immediately and must re-pair with a new code to reconnect.",
      ),
    );
    const actions = el("div", "modal-actions");
    const cancelBtn = el("button", "btn btn-sm", "Cancel") as HTMLButtonElement;
    cancelBtn.type = "button";
    cancelBtn.addEventListener("click", () => {
      this.pendingUnpairDevice = null;
      this.renderModal();
    });
    const confirmBtn = el(
      "button",
      "btn btn-sm btn-ghost-danger",
      "Unpair",
    ) as HTMLButtonElement;
    confirmBtn.type = "button";
    confirmBtn.style.borderColor = "var(--danger-border)";
    confirmBtn.style.background = "var(--danger-tint)";
    confirmBtn.addEventListener("click", () => {
      const targetId = pending.id;
      this.pendingUnpairDevice = null;
      this.renderModal();
      this.cb.onUnpairDevice(targetId);
    });
    actions.appendChild(cancelBtn);
    actions.appendChild(confirmBtn);
    card.appendChild(actions);
    backdrop.appendChild(card);
    backdrop.addEventListener("click", (e) => {
      if (e.target === backdrop) {
        this.pendingUnpairDevice = null;
        this.renderModal();
      }
    });
    this.modalEl = backdrop;
    document.body.appendChild(backdrop);
  }
}
