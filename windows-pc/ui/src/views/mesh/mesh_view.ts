import type {
  ActivePeekSession,
  ActiveStreamSession,
  CaptureSettings,
  CaptureSnapshot,
  DiscoveredPeer,
  LatestCamFrameView,
  MeshActivityItem,
  MeshPeerLinkView,
  MeshSnapshot,
  MeshSyncRuleView,
  PinnedMediaRoot,
  StreamSnapshot,
  SyncRuleKind,
} from "../../ipc/tauri_bridge";

export interface MeshViewCallbacks {
  onPairManual: (host: string, port: number, pin: string) => Promise<void>;
  onPairQrUri: (uri: string) => Promise<void>;
  onPickFolder: () => Promise<string | null>;
  onAddRule: (
    kind: SyncRuleKind,
    localDir: string,
    peerDeviceId: string,
    sourceLabel: string | null,
  ) => Promise<void>;
  onToggleRule: (ruleId: string, enabled: boolean) => Promise<void>;
  onRemoveRule: (ruleId: string) => Promise<void>;
  onScanNow: () => Promise<void>;
  onWakePeer: (
    deviceName: string,
    macAddress: string,
    lastKnownHost: string,
  ) => Promise<void>;
  onPinMediaFolder: () => Promise<void>;
  onToggleMediaRoot: (rootId: string, enabled: boolean) => Promise<void>;
  onRemoveMediaRoot: (rootId: string) => Promise<void>;
  onStopStream: (sessionId: string) => Promise<void>;
  onUpdateCaptureSettings: (settings: CaptureSettings) => Promise<void>;
  onStopPeek: (sessionId: string) => Promise<void>;
  onStopMic: () => Promise<void>;
  onStopCam: () => Promise<void>;
  onStopPcAudioListen: (sessionId?: string | null) => Promise<void>;
  onGetLatestCamFrame: () => Promise<LatestCamFrameView | null>;
  onCopyMjpegUrl: (url: string) => Promise<void>;
}

function formatBytesShort(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return "0 B";
  if (bytes >= 1024 * 1024 * 1024) {
    return `${(bytes / (1024 * 1024 * 1024)).toFixed(1)} GB`;
  }
  if (bytes >= 1024 * 1024) {
    return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  }
  if (bytes >= 1024) {
    return `${Math.round(bytes / 1024)} KB`;
  }
  return `${Math.round(bytes)} B`;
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

function formatTime(tsMs: number): string {
  try {
    return new Date(tsMs).toLocaleTimeString([], {
      hour: "2-digit",
      minute: "2-digit",
    });
  } catch {
    return "";
  }
}

function buildPrimaryOrbSvg(): SVGSVGElement {
  const svg = svgEl("svg", {
    viewBox: "0 0 200 200",
    width: 200,
    height: 200,
    class: "mesh-orb-svg",
  });
  const defs = svgEl("defs");
  const grad = svgEl("linearGradient", {
    id: "mesh-sweep-grad",
    x1: "0%",
    y1: "100%",
    x2: "100%",
    y2: "0%",
  });
  grad.appendChild(
    svgEl("stop", { offset: "0%", "stop-color": "#2DD4BF", "stop-opacity": 0.18 }),
  );
  grad.appendChild(
    svgEl("stop", { offset: "100%", "stop-color": "#2DD4BF", "stop-opacity": 0.01 }),
  );
  defs.appendChild(grad);
  svg.appendChild(defs);
  svg.appendChild(
    svgEl("path", {
      d: "M 100 100 L 156 20 A 96 96 0 0 1 192 68 Z",
      fill: "url(#mesh-sweep-grad)",
      class: "hub-radar-sweep",
    }),
  );
  svg.appendChild(
    svgEl("circle", {
      cx: 100,
      cy: 100,
      r: 84,
      fill: "none",
      stroke: "rgba(255,255,255,0.16)",
      "stroke-width": 3.5,
      "stroke-dasharray": "1.1 7.7",
    }),
  );
  svg.appendChild(
    svgEl("circle", {
      cx: 100,
      cy: 100,
      r: 98,
      fill: "none",
      stroke: "rgba(255,255,255,0.06)",
      "stroke-width": 1,
    }),
  );
  return svg;
}

function buildDesktopGlyph(): SVGSVGElement {
  const svg = svgEl("svg", {
    viewBox: "0 0 24 24",
    width: 34,
    height: 34,
    fill: "none",
    stroke: "#F5F7FA",
    "stroke-width": 1.6,
    "stroke-linecap": "round",
    "stroke-linejoin": "round",
  });
  svg.appendChild(svgEl("rect", { x: 3, y: 4, width: 18, height: 12, rx: 2 }));
  svg.appendChild(svgEl("path", { d: "M8 20h8" }));
  svg.appendChild(svgEl("path", { d: "M12 16v4" }));
  svg.appendChild(svgEl("circle", { cx: 12, cy: 10, r: 1.6, fill: "#34D399", stroke: "none" }));
  return svg;
}

/**
 * Optical Glass v5 Phase 8 View: PC ↔ PC Mesh, Watched Beam Folder & Auto-Backup Console.
 * Strictly zero `innerHTML`: every label, peer name, path, and activity entry uses `textContent`.
 */
export class MeshView {
  readonly element: HTMLElement;
  private readonly cb: MeshViewCallbacks;

  private readonly primaryNameEl: HTMLDivElement;
  private readonly nodeColumn: HTMLDivElement;
  private readonly rulesBadge: HTMLSpanElement;
  private readonly rulesList: HTMLDivElement;
  private readonly activityList: HTMLDivElement;
  private readonly streamList: HTMLDivElement;
  private readonly captureList: HTMLDivElement;
  private readonly streamTabBtn: HTMLButtonElement;
  private readonly captureTabBtn: HTMLButtonElement;
  private readonly activityTabBtn: HTMLButtonElement;
  private readonly pinFolderBtn: HTMLButtonElement;
  private readonly beamSvg: SVGSVGElement;
  private readonly graphWrap: HTMLDivElement;
  private readonly hubDisc: HTMLDivElement;

  private modalEl: HTMLDivElement | null = null;
  private panel2Tab: "stream" | "capture" | "activity" = "stream";
  private camPollTimer: number | null = null;
  private camImgEl: HTMLImageElement | null = null;
  private discoveredPeers: DiscoveredPeer[] = [];
  private streamSnapshot: StreamSnapshot = {
    roots: [],
    activeSessions: [],
  };
  private captureSnapshot: CaptureSnapshot = {
    settings: {
      allowScreenPeek: true,
      allowLanMic: true,
      allowLanCam: true,
      monitorMicLocally: false,
      allowPcAudioListen: true,
    },
    displays: [],
    activePeeks: [],
    mic: {
      active: false,
      transport: "idle",
      sampleRate: 16000,
      vuLevel: 0,
      packetsReceived: 0,
    },
    cam: {
      active: false,
      width: 0,
      height: 0,
      fps: 0,
      frameSeq: 0,
    },
    audioListen: {
      active: false,
      listenerCount: 0,
      sampleRate: 48000,
      channels: 2,
      vuLevel: 0,
      sessions: [],
    },
  };
  private snapshot: MeshSnapshot = {
    localDeviceName: "This PC",
    peers: [],
    syncRules: [],
    activeRuleCount: 0,
    activityLog: [],
  };

  constructor(callbacks: MeshViewCallbacks) {
    this.cb = callbacks;
    this.element = el("div", "mesh-view");

    // Left Spatial Mesh Stage
    const stage = el("section", "mesh-stage");
    const stageHeader = el("div", "mesh-stage-header");
    const headerTitle = el("div");
    headerTitle.appendChild(el("h2", "remote-card-title", "PC ↔ PC Local Mesh"));
    headerTitle.appendChild(
      el(
        "p",
        "remote-card-sub",
        "Direct pinned TLS 1.3 links without a phone in the middle",
      ),
    );
    const pairBtn = el("button", "btn btn-pearl btn-sm", "+ Pair PC");
    pairBtn.type = "button";
    pairBtn.addEventListener("click", () => this.openPairModal());
    stageHeader.appendChild(headerTitle);
    stageHeader.appendChild(pairBtn);
    stage.appendChild(stageHeader);

    this.graphWrap = el("div", "mesh-graph");
    this.beamSvg = svgEl("svg", { class: "mesh-beams-svg" });
    this.graphWrap.appendChild(this.beamSvg);

    const hubCol = el("div", "mesh-hub-col");
    const orbBox = el("div", "mesh-orb-box");
    orbBox.appendChild(buildPrimaryOrbSvg());
    this.hubDisc = el("div", "mesh-hub-disc glass-panel");
    this.hubDisc.appendChild(buildDesktopGlyph());
    orbBox.appendChild(this.hubDisc);
    hubCol.appendChild(orbBox);

    this.primaryNameEl = el("div", "mesh-primary-name", "This PC");
    hubCol.appendChild(this.primaryNameEl);
    hubCol.appendChild(el("div", "mesh-primary-tag mono", "MESH PRIMARY"));
    this.graphWrap.appendChild(hubCol);

    this.nodeColumn = el("div", "mesh-nodes-col");
    this.graphWrap.appendChild(this.nodeColumn);
    stage.appendChild(this.graphWrap);
    this.element.appendChild(stage);

    // Right Stacked Glass Panels
    const side = el("aside", "mesh-side");

    const rulesCard = el("section", "remote-card glass-panel mesh-panel");
    const rulesHead = el("div", "remote-card-header");
    const rulesTitleWrap = el("div");
    rulesTitleWrap.appendChild(
      el("h2", "remote-card-title", "Beam Folder & Auto-Backup"),
    );
    rulesTitleWrap.appendChild(
      el("p", "remote-card-sub", "Zero-touch watched directory sync rules"),
    );
    this.rulesBadge = el("span", "status-pill success mono", "0 Active");
    rulesHead.appendChild(rulesTitleWrap);
    rulesHead.appendChild(this.rulesBadge);
    rulesCard.appendChild(rulesHead);

    this.rulesList = el("div", "mesh-list");
    rulesCard.appendChild(this.rulesList);

    const rulesFooter = el("div", "mesh-panel-footer");
    const scanBtn = el("button", "btn btn-sm", "Scan Now");
    scanBtn.type = "button";
    scanBtn.addEventListener("click", () => {
      void this.cb.onScanNow();
    });
    const addRuleBtn = el("button", "btn btn-sm", "+ Add Sync Rule");
    addRuleBtn.type = "button";
    addRuleBtn.addEventListener("click", () => this.openAddRuleModal());
    rulesFooter.appendChild(scanBtn);
    rulesFooter.appendChild(addRuleBtn);
    rulesCard.appendChild(rulesFooter);
    side.appendChild(rulesCard);

    const activityCard = el("section", "remote-card glass-panel mesh-panel");
    const actHead = el("div", "remote-card-header");
    const actTitleWrap = el("div");
    actTitleWrap.appendChild(
      el("h2", "remote-card-title", "Live Stream & Console"),
    );
    actTitleWrap.appendChild(
      el("p", "remote-card-sub", "Pinned HTTP 206 Range shares & mesh log"),
    );
    actHead.appendChild(actTitleWrap);
    this.pinFolderBtn = el("button", "btn btn-sm", "+ Pin Folder");
    this.pinFolderBtn.type = "button";
    this.pinFolderBtn.addEventListener("click", () => {
      void this.cb.onPinMediaFolder();
    });
    actHead.appendChild(this.pinFolderBtn);
    activityCard.appendChild(actHead);

    const miniTabs = el("div", "stream-mini-tabs");
    this.streamTabBtn = el("button", "cont-chip active", "HTTP 206 & Shares");
    this.streamTabBtn.type = "button";
    this.streamTabBtn.addEventListener("click", () => {
      this.panel2Tab = "stream";
      this.syncPanel2Tabs();
    });
    this.captureTabBtn = el("button", "cont-chip", "Screen & Cam");
    this.captureTabBtn.type = "button";
    this.captureTabBtn.addEventListener("click", () => {
      this.panel2Tab = "capture";
      this.syncPanel2Tabs();
    });
    this.activityTabBtn = el("button", "cont-chip", "Activity Log");
    this.activityTabBtn.type = "button";
    this.activityTabBtn.addEventListener("click", () => {
      this.panel2Tab = "activity";
      this.syncPanel2Tabs();
    });
    miniTabs.appendChild(this.streamTabBtn);
    miniTabs.appendChild(this.captureTabBtn);
    miniTabs.appendChild(this.activityTabBtn);
    activityCard.appendChild(miniTabs);

    this.streamList = el("div", "mesh-list");
    this.captureList = el("div", "mesh-list");
    this.activityList = el("div", "mesh-list");
    activityCard.appendChild(this.streamList);
    activityCard.appendChild(this.captureList);
    activityCard.appendChild(this.activityList);
    activityCard.appendChild(
      el("p", "hud-note", "All streams encrypted end-to-end on LAN"),
    );
    side.appendChild(activityCard);

    this.element.appendChild(side);
    window.addEventListener("resize", () => this.drawBeams());
    this.syncPanel2Tabs();
    this.render();
  }

  setSnapshot(snapshot: MeshSnapshot): void {
    this.snapshot = snapshot;
    this.render();
  }

  setStreamSnapshot(streamSnapshot: StreamSnapshot): void {
    this.streamSnapshot = streamSnapshot;
    this.renderStreamPanel();
  }

  setCaptureSnapshot(captureSnapshot: CaptureSnapshot): void {
    this.captureSnapshot = captureSnapshot;
    this.renderCapturePanel();
    this.syncCamPolling();
  }

  setDiscoveredPeers(peers: DiscoveredPeer[]): void {
    this.discoveredPeers = peers;
  }

  private syncPanel2Tabs(): void {
    const showStream = this.panel2Tab === "stream";
    const showCapture = this.panel2Tab === "capture";
    const showActivity = this.panel2Tab === "activity";
    this.streamTabBtn.className = `cont-chip${showStream ? " active" : ""}`;
    this.captureTabBtn.className = `cont-chip${showCapture ? " active" : ""}`;
    this.activityTabBtn.className = `cont-chip${showActivity ? " active" : ""}`;
    this.streamList.style.display = showStream ? "flex" : "none";
    this.captureList.style.display = showCapture ? "flex" : "none";
    this.activityList.style.display = showActivity ? "flex" : "none";
    this.pinFolderBtn.style.display = showStream ? "inline-flex" : "none";
    this.syncCamPolling();
  }

  private syncCamPolling(): void {
    const shouldPoll =
      this.panel2Tab === "capture" && this.captureSnapshot.cam.active;
    if (!shouldPoll) {
      if (this.camPollTimer !== null) {
        window.clearInterval(this.camPollTimer);
        this.camPollTimer = null;
      }
      return;
    }
    if (this.camPollTimer !== null) return;
    const pollOnce = () => {
      void this.cb.onGetLatestCamFrame().then((frame) => {
        if (!frame || !this.camImgEl) return;
        if (frame.mimeType !== "image/jpeg" || !frame.base64Data) return;
        this.camImgEl.src = `data:image/jpeg;base64,${frame.base64Data}`;
      });
    };
    pollOnce();
    this.camPollTimer = window.setInterval(pollOnce, 200);
  }

  private render(): void {
    this.primaryNameEl.textContent = this.snapshot.localDeviceName || "This PC";
    this.rulesBadge.textContent = `${this.snapshot.activeRuleCount} Active`;
    this.rulesBadge.className = `status-pill ${
      this.snapshot.activeRuleCount > 0 ? "success" : "muted"
    } mono`;

    this.renderPeers(this.snapshot.peers);
    this.renderRules(this.snapshot.syncRules);
    this.renderStreamPanel();
    this.renderCapturePanel();
    this.renderActivity(this.snapshot.activityLog);

    window.requestAnimationFrame(() => this.drawBeams());
  }

  private renderCapturePanel(): void {
    const snap = this.captureSnapshot;
    const s = snap.settings;
    const children: HTMLElement[] = [];

    // Privacy & routing toggle chips
    const toggles = el("div", "capture-toggle-grid");
    const makeToggle = (
      label: string,
      active: boolean,
      onClick: () => void,
    ): HTMLButtonElement => {
      const btn = el(
        "button",
        `status-pill ${active ? "success" : "muted"} cont-pill-btn mono`,
        `${label}: ${active ? "ON" : "OFF"}`,
      );
      btn.type = "button";
      btn.addEventListener("click", onClick);
      return btn;
    };

    toggles.appendChild(
      makeToggle("Peek", s.allowScreenPeek, () => {
        void this.cb.onUpdateCaptureSettings({
          ...s,
          allowScreenPeek: !s.allowScreenPeek,
        });
      }),
    );
    toggles.appendChild(
      makeToggle("Mic", s.allowLanMic, () => {
        void this.cb.onUpdateCaptureSettings({
          ...s,
          allowLanMic: !s.allowLanMic,
        });
      }),
    );
    toggles.appendChild(
      makeToggle("Cam", s.allowLanCam, () => {
        void this.cb.onUpdateCaptureSettings({
          ...s,
          allowLanCam: !s.allowLanCam,
        });
      }),
    );
    toggles.appendChild(
      makeToggle("Monitor", s.monitorMicLocally, () => {
        void this.cb.onUpdateCaptureSettings({
          ...s,
          monitorMicLocally: !s.monitorMicLocally,
        });
      }),
    );
    toggles.appendChild(
      makeToggle("PC Audio", s.allowPcAudioListen, () => {
        void this.cb.onUpdateCaptureSettings({
          ...s,
          allowPcAudioListen: !s.allowPcAudioListen,
        });
      }),
    );
    children.push(toggles);

    // Private Listening (PC Audio -> Phone) card
    const audioListen = snap.audioListen ?? {
      active: false,
      listenerCount: 0,
      sampleRate: 48000,
      channels: 2,
      vuLevel: 0,
      sessions: [],
    };
    const audioRow = el(
      "div",
      `mesh-rule-row${audioListen.active ? " stream-active-row" : ""}`,
    );
    const audioInfo = el("div", "mesh-rule-info");
    const audioTop = el("div", "mesh-node-top");
    audioTop.appendChild(
      el("span", `mesh-node-dot${audioListen.active ? " online" : ""}`),
    );
    audioTop.appendChild(
      el(
        "div",
        "mesh-activity-title",
        audioListen.active
          ? `Private Listening · ${audioListen.listenerCount} listener${audioListen.listenerCount === 1 ? "" : "s"}`
          : "Private Listening · Idle",
      ),
    );
    audioInfo.appendChild(audioTop);
    const audioVuTrack = el("div", "capture-vu-track");
    const audioVuFill = el("div", "capture-vu-fill");
    const audioPct = Math.round(
      Math.max(0, Math.min(1, audioListen.vuLevel)) * 100,
    );
    audioVuFill.style.width = `${audioPct}%`;
    audioVuTrack.appendChild(audioVuFill);
    audioInfo.appendChild(audioVuTrack);
    const listenerNames =
      audioListen.sessions.length > 0
        ? ` (${audioListen.sessions.map((sess) => sess.peerDeviceName).join(", ")})`
        : "";
    const audioSubText = audioListen.active
      ? `${(audioListen.sampleRate / 1000).toFixed(0)} kHz Stereo PCM${listenerNames}`
      : "Lower TV/speaker volume rather than muting master audio (loopback captures silence when muted)";
    audioInfo.appendChild(el("div", "mesh-rule-sub mono", audioSubText));
    audioRow.appendChild(audioInfo);
    if (audioListen.active) {
      const stopAudioBtn = el("button", "btn btn-sm btn-danger", "Stop Audio");
      stopAudioBtn.type = "button";
      stopAudioBtn.addEventListener("click", () => {
        void this.cb.onStopPcAudioListen(null);
      });
      audioRow.appendChild(stopAudioBtn);
    }
    children.push(audioRow);

    // Displays & active Screen Peeks
    const peekSummary = el("div", "mesh-rule-row");
    const peekInfo = el("div", "mesh-rule-info");
    peekInfo.appendChild(
      el(
        "div",
        "mesh-activity-title",
        `${snap.displays.length} Display${snap.displays.length === 1 ? "" : "s"} Ready`,
      ),
    );
    peekInfo.appendChild(
      el(
        "div",
        "mesh-rule-sub mono",
        snap.activePeeks.length > 0
          ? `${snap.activePeeks.length} active Screen Peek stream${snap.activePeeks.length === 1 ? "" : "s"}`
          : "No active phone Screen Peek streams",
      ),
    );
    peekSummary.appendChild(peekInfo);
    children.push(peekSummary);

    for (const peek of snap.activePeeks) {
      children.push(this.buildPeekSessionRow(peek));
    }

    // LAN Mic VU strip
    const micRow = el(
      "div",
      `mesh-rule-row${snap.mic.active ? " stream-active-row" : ""}`,
    );
    const micInfo = el("div", "mesh-rule-info");
    const micTop = el("div", "mesh-node-top");
    micTop.appendChild(
      el("span", `mesh-node-dot${snap.mic.active ? " online" : ""}`),
    );
    micTop.appendChild(
      el(
        "div",
        "mesh-activity-title",
        snap.mic.active
          ? `LAN Mic · ${snap.mic.peerDeviceName ?? "Phone"}`
          : "LAN Mic · Idle",
      ),
    );
    micInfo.appendChild(micTop);
    const vuTrack = el("div", "capture-vu-track");
    const vuFill = el("div", "capture-vu-fill");
    const pct = Math.round(Math.max(0, Math.min(1, snap.mic.vuLevel)) * 100);
    vuFill.style.width = `${pct}%`;
    vuTrack.appendChild(vuFill);
    micInfo.appendChild(vuTrack);
    const micSubText = snap.mic.active
      ? `${snap.mic.transport.toUpperCase()}${snap.mic.udpPort ? ` :${snap.mic.udpPort}` : ""} · ${snap.mic.sampleRate} Hz · ${snap.mic.packetsReceived} pkts`
      : "Monitor OFF by default to prevent speaker feedback";
    micInfo.appendChild(el("div", "mesh-rule-sub mono", micSubText));
    micRow.appendChild(micInfo);
    if (snap.mic.active) {
      const stopMicBtn = el("button", "btn btn-sm btn-danger", "Stop Mic");
      stopMicBtn.type = "button";
      stopMicBtn.addEventListener("click", () => {
        void this.cb.onStopMic();
      });
      micRow.appendChild(stopMicBtn);
    }
    children.push(micRow);

    // LAN Cam preview card
    const camRow = el(
      "div",
      `mesh-rule-row capture-cam-card${snap.cam.active ? " stream-active-row" : ""}`,
    );
    const camHead = el("div", "capture-cam-head");
    const camTitle = el(
      "div",
      "mesh-activity-title",
      snap.cam.active
        ? `LAN Cam · ${snap.cam.peerDeviceName ?? "Phone"}`
        : "LAN Cam · Idle",
    );
    camHead.appendChild(camTitle);
    const camMeta = el(
      "span",
      "mesh-rule-sub mono",
      snap.cam.active
        ? `${snap.cam.width}x${snap.cam.height} · ${snap.cam.fps.toFixed(1)} FPS`
        : "OBS / VLC MJPEG ready",
    );
    camHead.appendChild(camMeta);
    camRow.appendChild(camHead);

    if (snap.cam.active) {
      if (!this.camImgEl) {
        this.camImgEl = el("img", "capture-cam-preview");
        this.camImgEl.alt = "Live LAN Cam preview";
      }
      camRow.appendChild(this.camImgEl);

      const camActions = el("div", "mesh-rule-actions");
      if (snap.cam.mjpegUrl) {
        const mjpegUrl = snap.cam.mjpegUrl;
        const copyBtn = el("button", "btn btn-sm", "Copy OBS URL");
        copyBtn.type = "button";
        copyBtn.addEventListener("click", () => {
          void this.cb.onCopyMjpegUrl(mjpegUrl);
        });
        camActions.appendChild(copyBtn);
      }
      const stopCamBtn = el("button", "btn btn-sm btn-danger", "Stop Cam");
      stopCamBtn.type = "button";
      stopCamBtn.addEventListener("click", () => {
        void this.cb.onStopCam();
      });
      camActions.appendChild(stopCamBtn);
      camRow.appendChild(camActions);
    } else {
      this.camImgEl = null;
    }
    children.push(camRow);

    this.captureList.replaceChildren(...children);
  }

  private buildPeekSessionRow(peek: ActivePeekSession): HTMLDivElement {
    const row = el("div", "mesh-rule-row stream-active-row");
    const info = el("div", "mesh-rule-info");
    info.appendChild(
      el("div", "mesh-rule-path mono", `${peek.peerDeviceName} · ${peek.displayId}`),
    );
    info.appendChild(
      el("div", "mesh-rule-sub mono", `${peek.fps} FPS · max ${peek.maxWidth}px`),
    );
    const stopBtn = el("button", "btn btn-sm btn-danger", "Stop");
    stopBtn.type = "button";
    stopBtn.addEventListener("click", () => {
      void this.cb.onStopPeek(peek.sessionId);
    });
    row.appendChild(info);
    row.appendChild(stopBtn);
    return row;
  }

  private renderStreamPanel(): void {
    const children: HTMLElement[] = [];
    for (const sess of this.streamSnapshot.activeSessions) {
      children.push(this.buildStreamSessionRow(sess));
    }
    for (const root of this.streamSnapshot.roots) {
      children.push(this.buildMediaRootRow(root));
    }
    if (children.length === 0) {
      this.streamList.replaceChildren(
        el(
          "div",
          "mesh-empty",
          "Pin a folder (e.g. D:\\Movies) so your phone can browse and stream via HTTP 206 without copying.",
        ),
      );
      return;
    }
    this.streamList.replaceChildren(...children);
  }

  private buildStreamSessionRow(sess: ActiveStreamSession): HTMLDivElement {
    const row = el("div", "mesh-rule-row stream-active-row");
    const info = el("div", "mesh-rule-info");
    const top = el("div", "mesh-node-top");
    top.appendChild(el("span", "mesh-node-dot online"));
    top.appendChild(el("div", "mesh-rule-path mono", sess.fileName));
    info.appendChild(top);
    const speedMb = (sess.speedBytesPerSec / (1024 * 1024)).toFixed(1);
    info.appendChild(
      el(
        "div",
        "mesh-rule-sub mono",
        `${sess.peerDeviceName} · ${formatBytesShort(sess.byteOffset)} / ${formatBytesShort(sess.totalBytes)} · ${speedMb} MB/s`,
      ),
    );
    const actions = el("div", "mesh-rule-actions");
    actions.appendChild(el("span", "status-pill success mono", "206"));
    const stopBtn = el("button", "btn btn-sm btn-danger", "Stop");
    stopBtn.type = "button";
    stopBtn.addEventListener("click", () => {
      void this.cb.onStopStream(sess.sessionId);
    });
    actions.appendChild(stopBtn);
    row.appendChild(info);
    row.appendChild(actions);
    return row;
  }

  private buildMediaRootRow(root: PinnedMediaRoot): HTMLDivElement {
    const row = el("div", "mesh-rule-row");
    const info = el("div", "mesh-rule-info");
    info.appendChild(el("div", "mesh-activity-title", root.label));
    info.appendChild(el("div", "mesh-rule-sub mono", root.path));
    const actions = el("div", "mesh-rule-actions");
    const toggleBtn = el(
      "button",
      `status-pill ${root.enabled ? "success" : "muted"} cont-pill-btn mono`,
      root.enabled ? "ON" : "OFF",
    );
    toggleBtn.type = "button";
    toggleBtn.addEventListener("click", () => {
      void this.cb.onToggleMediaRoot(root.id, !root.enabled);
    });
    const delBtn = el("button", "btn btn-sm cont-clear-btn", "✕");
    delBtn.type = "button";
    delBtn.title = "Unpin folder";
    delBtn.setAttribute("aria-label", "Unpin folder");
    delBtn.addEventListener("click", () => {
      void this.cb.onRemoveMediaRoot(root.id);
    });
    actions.appendChild(toggleBtn);
    actions.appendChild(delBtn);
    row.appendChild(info);
    row.appendChild(actions);
    return row;
  }

  private renderPeers(peers: MeshPeerLinkView[]): void {
    if (peers.length === 0) {
      this.nodeColumn.replaceChildren(
        el(
          "div",
          "mesh-empty",
          "No paired peers yet. Click + Pair PC to link another Windows PC directly over TLS 1.3.",
        ),
      );
      return;
    }

    const cards = peers.slice(0, 6).map((peer) => {
      const online = peer.status === "connected";
      const card = el(
        "article",
        `mesh-node-card glass-panel${online ? " online" : ""}`,
      );
      card.dataset.online = online ? "1" : "0";

      const left = el("div", "mesh-node-info");
      const top = el("div", "mesh-node-top");
      top.appendChild(
        el("span", `mesh-node-dot${online ? " online" : ""}`),
      );
      top.appendChild(el("div", "mesh-node-name", peer.deviceName));
      left.appendChild(top);

      const kindLabel = peer.platform.toLowerCase() === "android" ? "Android" : "PC ↔ PC";
      const subText = online
        ? `${kindLabel} · ${peer.latencyMs ?? 1} ms`
        : peer.status === "reconnecting"
          ? `${kindLabel} · Reconnecting…`
          : peer.status === "unauthorized"
            ? `${kindLabel} · Revoked`
            : peer.macAddress
              ? "Offline · WoL ready"
              : "Offline";
      left.appendChild(
        el("div", `mesh-node-sub mono${online ? " online" : ""}`, subText),
      );
      card.appendChild(left);

      if (!online && peer.macAddress) {
        const wakeBtn = el("button", "btn btn-sm", "Wake");
        wakeBtn.type = "button";
        wakeBtn.addEventListener("click", () => {
          void this.cb.onWakePeer(
            peer.deviceName,
            peer.macAddress ?? "",
            peer.lastKnownHost,
          );
        });
        card.appendChild(wakeBtn);
      } else {
        const badgeText =
          peer.activeRulesCount > 0
            ? `${peer.activeRulesCount} Rule${peer.activeRulesCount === 1 ? "" : "s"}`
            : online
              ? "Linked"
              : "Idle";
        card.appendChild(
          el(
            "span",
            `status-pill ${online ? "success" : "muted"} mono`,
            badgeText,
          ),
        );
      }
      return card;
    });

    this.nodeColumn.replaceChildren(...cards);
  }

  private renderRules(rules: MeshSyncRuleView[]): void {
    if (rules.length === 0) {
      this.rulesList.replaceChildren(
        el(
          "div",
          "mesh-empty",
          "No sync rules configured. Add a watched Beam Folder or an Auto-Backup inbox rule.",
        ),
      );
      return;
    }

    const rows = rules.map((rule) => {
      const row = el("div", "mesh-rule-row");
      const info = el("div", "mesh-rule-info");
      const route =
        rule.kind === "beamFolder"
          ? `${rule.localDir} → ${rule.peerDeviceName}`
          : `${rule.peerDeviceName} ${rule.sourceLabel} → ${rule.localDir}`;
      info.appendChild(el("div", "mesh-rule-path mono", route));
      const detail =
        rule.kind === "beamFolder"
          ? `Instant LAN watch · ${rule.syncedFileCount} beamed`
          : `Incremental SHA-256 · ${rule.syncedFileCount} saved`;
      info.appendChild(el("div", "mesh-rule-sub", detail));

      const actions = el("div", "mesh-rule-actions");
      const toggleBtn = el(
        "button",
        `status-pill ${rule.enabled ? "success" : "muted"} cont-pill-btn mono`,
        rule.enabled ? "ON" : "OFF",
      );
      toggleBtn.type = "button";
      toggleBtn.addEventListener("click", () => {
        void this.cb.onToggleRule(rule.id, !rule.enabled);
      });

      const delBtn = el("button", "btn btn-sm cont-clear-btn", "✕");
      delBtn.type = "button";
      delBtn.title = "Remove sync rule";
      delBtn.setAttribute("aria-label", "Remove sync rule");
      delBtn.addEventListener("click", () => {
        void this.cb.onRemoveRule(rule.id);
      });

      actions.appendChild(toggleBtn);
      actions.appendChild(delBtn);
      row.appendChild(info);
      row.appendChild(actions);
      return row;
    });

    this.rulesList.replaceChildren(...rows);
  }

  private renderActivity(items: MeshActivityItem[]): void {
    if (items.length === 0) {
      this.activityList.replaceChildren(
        el(
          "div",
          "mesh-empty",
          "Auto-beam transfers and incremental backup activity will appear here.",
        ),
      );
      return;
    }

    const rows = items.slice(0, 10).map((item) => {
      const row = el("div", "mesh-activity-row");
      const info = el("div", "mesh-rule-info");
      info.appendChild(el("div", "mesh-activity-title", item.title));
      info.appendChild(
        el(
          "div",
          "mesh-rule-sub mono",
          `${item.peerDeviceName}${item.detail ? ` · ${item.detail}` : ""}`,
        ),
      );
      row.appendChild(info);
      row.appendChild(
        el("span", "mesh-activity-time mono", formatTime(item.timestampMs)),
      );
      return row;
    });

    this.activityList.replaceChildren(...rows);
  }

  private drawBeams(): void {
    const gr = this.graphWrap.getBoundingClientRect();
    const hr = this.hubDisc.getBoundingClientRect();
    if (gr.width <= 0 || gr.height <= 0 || hr.width <= 0) return;

    this.beamSvg.setAttribute("viewBox", `0 0 ${gr.width} ${gr.height}`);
    const cx = hr.left - gr.left + hr.width / 2;
    const cy = hr.top - gr.top + hr.height / 2;
    const radius = hr.width / 2;

    const nodes = this.nodeColumn.querySelectorAll<HTMLElement>(".mesh-node-card");
    const paths: SVGElement[] = [];

    nodes.forEach((node) => {
      const nr = node.getBoundingClientRect();
      const tx = nr.left - gr.left;
      const ty = nr.top - gr.top + nr.height / 2;
      const angle = Math.atan2(ty - cy, tx - cx);
      const sx = cx + Math.cos(angle) * radius;
      const sy = cy + Math.sin(angle) * radius;
      const midX = sx + (tx - sx) * 0.5;
      const d = `M ${sx.toFixed(1)} ${sy.toFixed(1)} C ${midX.toFixed(1)} ${sy.toFixed(1)}, ${midX.toFixed(1)} ${ty.toFixed(1)}, ${tx.toFixed(1)} ${ty.toFixed(1)}`;
      const online = node.dataset.online === "1";

      if (online) {
        paths.push(
          svgEl("path", {
            d,
            fill: "none",
            stroke: "#2DD4BF",
            "stroke-opacity": 0.2,
            "stroke-width": 5,
          }),
        );
        paths.push(
          svgEl("path", {
            d,
            fill: "none",
            stroke: "#34D399",
            "stroke-width": 1.8,
            class: "mesh-beam-live",
          }),
        );
      } else {
        paths.push(
          svgEl("path", {
            d,
            fill: "none",
            stroke: "rgba(148,155,166,0.35)",
            "stroke-width": 1.4,
            "stroke-dasharray": "3 6",
          }),
        );
      }
    });

    this.beamSvg.replaceChildren(...paths);
  }

  private closeModal(): void {
    if (this.modalEl) {
      this.modalEl.remove();
      this.modalEl = null;
    }
  }

  private openPairModal(): void {
    this.closeModal();
    const backdrop = el("div", "modal-backdrop");
    const card = el("div", "modal-card glass-panel");
    card.appendChild(el("h3", undefined, "Pair Another Windows PC"));
    card.appendChild(
      el(
        "p",
        undefined,
        "Open + Pair Device on the other PC, then enter its IP & 6-digit PIN or paste its QR URI.",
      ),
    );

    const nearbyUnpaired = this.discoveredPeers.filter((p) => !p.isPaired);
    const hostInput = el("input", "remote-modal-input mono");
    hostInput.type = "text";
    hostInput.placeholder = "192.168.1.25";
    const portInput = el("input", "remote-modal-input mono");
    portInput.type = "number";
    portInput.value = "45821";
    const pinInput = el("input", "remote-modal-input mono");
    pinInput.type = "text";
    pinInput.maxLength = 6;
    pinInput.placeholder = "6-digit PIN";

    if (nearbyUnpaired.length > 0) {
      const chips = el("div", "cont-chips-row");
      for (const peer of nearbyUnpaired.slice(0, 4)) {
        const chip = el("button", "cont-chip mono", `${peer.deviceName} · ${peer.host}`);
        chip.type = "button";
        chip.addEventListener("click", () => {
          hostInput.value = peer.host;
          portInput.value = String(peer.httpsPort);
          pinInput.focus();
        });
        chips.appendChild(chip);
      }
      card.appendChild(chips);
    }

    card.appendChild(hostInput);
    card.appendChild(portInput);
    card.appendChild(pinInput);

    const uriInput = el("input", "remote-modal-input mono");
    uriInput.type = "text";
    uriInput.placeholder = "Or paste lanbeam://pair?v=1&... URI";
    card.appendChild(uriInput);

    const errEl = el("div", "hud-modal-error");
    errEl.style.display = "none";
    card.appendChild(errEl);

    const actions = el("div", "modal-actions");
    const cancelBtn = el("button", "btn btn-sm", "Cancel");
    cancelBtn.type = "button";
    cancelBtn.addEventListener("click", () => this.closeModal());

    const submitBtn = el("button", "btn btn-sm btn-pearl", "Pair PC");
    submitBtn.type = "button";
    submitBtn.addEventListener("click", () => {
      const uri = uriInput.value.trim();
      if (uri.length > 0) {
        this.closeModal();
        void this.cb.onPairQrUri(uri);
        return;
      }
      const host = hostInput.value.trim();
      const port = Number.parseInt(portInput.value, 10);
      const pin = pinInput.value.trim();
      if (!host || !Number.isFinite(port) || !/^\d{6}$/.test(pin)) {
        errEl.textContent = "Enter a valid IPv4, port, and 6-digit PIN (or paste a pairing URI).";
        errEl.style.display = "block";
        return;
      }
      this.closeModal();
      void this.cb.onPairManual(host, port, pin);
    });

    actions.appendChild(cancelBtn);
    actions.appendChild(submitBtn);
    card.appendChild(actions);
    backdrop.appendChild(card);
    backdrop.addEventListener("click", (e) => {
      if (e.target === backdrop) this.closeModal();
    });
    this.modalEl = backdrop;
    document.body.appendChild(backdrop);
    hostInput.focus();
  }

  private openAddRuleModal(): void {
    this.closeModal();
    const backdrop = el("div", "modal-backdrop");
    const card = el("div", "modal-card glass-panel");
    card.appendChild(el("h3", undefined, "Add Sync Rule"));
    card.appendChild(
      el(
        "p",
        undefined,
        "Watch a local folder to auto-beam new files, or receive incremental phone backups.",
      ),
    );

    const kindSelect = el("select", "remote-modal-input");
    const optBeam = el("option", undefined, "Beam Folder (Auto-Send → Peer)");
    optBeam.value = "beamFolder";
    const optBackup = el("option", undefined, "Auto-Backup Inbox (Phone → This PC)");
    optBackup.value = "autoBackupInbox";
    kindSelect.appendChild(optBeam);
    kindSelect.appendChild(optBackup);
    card.appendChild(kindSelect);

    const peerSelect = el("select", "remote-modal-input");
    for (const peer of this.snapshot.peers) {
      const opt = el("option", undefined, `${peer.deviceName} (${peer.platform})`);
      opt.value = peer.deviceId;
      peerSelect.appendChild(opt);
    }
    card.appendChild(peerSelect);

    const dirRow = el("div", "mesh-dir-row");
    const dirInput = el("input", "remote-modal-input mono");
    dirInput.type = "text";
    dirInput.placeholder = "D:\\LanBeam\\Outbox";
    const browseBtn = el("button", "btn btn-sm", "Browse…");
    browseBtn.type = "button";
    browseBtn.addEventListener("click", () => {
      void this.cb.onPickFolder().then((folder) => {
        if (folder) dirInput.value = folder;
      });
    });
    dirRow.appendChild(dirInput);
    dirRow.appendChild(browseBtn);
    card.appendChild(dirRow);

    const labelInput = el("input", "remote-modal-input");
    labelInput.type = "text";
    labelInput.placeholder = "Source label (e.g. DCIM/Screenshots)";
    card.appendChild(labelInput);

    const errEl = el("div", "hud-modal-error");
    errEl.style.display = "none";
    card.appendChild(errEl);

    const actions = el("div", "modal-actions");
    const cancelBtn = el("button", "btn btn-sm", "Cancel");
    cancelBtn.type = "button";
    cancelBtn.addEventListener("click", () => this.closeModal());

    const saveBtn = el("button", "btn btn-sm btn-pearl", "Save Rule");
    saveBtn.type = "button";
    saveBtn.addEventListener("click", () => {
      const peerId = peerSelect.value;
      const localDir = dirInput.value.trim();
      if (!peerId || !localDir) {
        errEl.textContent = "Select a paired device and local folder.";
        errEl.style.display = "block";
        return;
      }
      const kind = (kindSelect.value as SyncRuleKind) || "beamFolder";
      const label = labelInput.value.trim() || null;
      this.closeModal();
      void this.cb.onAddRule(kind, localDir, peerId, label);
    });

    actions.appendChild(cancelBtn);
    actions.appendChild(saveBtn);
    card.appendChild(actions);
    backdrop.appendChild(card);
    backdrop.addEventListener("click", (e) => {
      if (e.target === backdrop) this.closeModal();
    });
    this.modalEl = backdrop;
    document.body.appendChild(backdrop);
  }
}
