import type { InputMovieHotkey, InputSnapshot } from "../../ipc/tauri_bridge";

export interface InputPanelCallbacks {
  onTriggerHotkey: (hotkey: InputMovieHotkey) => Promise<void>;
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

const HOTKEYS: Array<{ id: InputMovieHotkey; label: string; danger?: boolean }> = [
  { id: "fullscreen", label: "Fullscreen" },
  { id: "subtitles", label: "Subtitles" },
  { id: "audio_track", label: "Audio" },
  { id: "screen_off", label: "Screen Off", danger: true },
];

/**
 * Optical Glass v5 Couch Trackpad & Keyboard Receiver + Movie Hotkeys panel.
 * Strictly zero `innerHTML`: all telemetry renders via `textContent`.
 */
export class InputPanel {
  readonly element: HTMLElement;
  private readonly cb: InputPanelCallbacks;

  private readonly transportPill: HTMLSpanElement;
  private readonly lastEventEl: HTMLDivElement;
  private readonly eventsCountEl: HTMLSpanElement;
  private readonly onlineCountEl: HTMLSpanElement;

  private snapshot: InputSnapshot = {
    transportMode: "wssFallback",
    udpPort: null,
    eventsHandledCount: 0,
    lastEventSummary: "Ready",
  };
  private onlineCount = 0;

  constructor(callbacks: InputPanelCallbacks) {
    this.cb = callbacks;
    this.element = el("div", "remote-grid");

    // Left Card: Receiver Status
    const receiverCard = el("div", "remote-card glass-panel");
    const leftHeader = el("div", "remote-card-header");
    leftHeader.appendChild(
      el("h2", "remote-card-title", "Couch Trackpad & Keyboard Receiver"),
    );
    this.transportPill = el(
      "span",
      "status-pill warning mono",
      "TLS WSS Fallback",
    );
    leftHeader.appendChild(this.transportPill);
    receiverCard.appendChild(leftHeader);

    receiverCard.appendChild(
      el(
        "p",
        "remote-card-sub",
        "Authenticated low-latency UDP for moves & scroll; reliable pinned-TLS WSS for clicks & typing.",
      ),
    );

    const lastBox = el("div", "remote-inset");
    lastBox.appendChild(el("span", "remote-kicker", "LAST INPUT EVENT"));
    this.lastEventEl = el("div", "input-last-event mono", "Ready");
    lastBox.appendChild(this.lastEventEl);
    receiverCard.appendChild(lastBox);

    const metricsRow = el("div", "input-metrics-row");
    const eventsTile = el("div", "input-metric-tile");
    eventsTile.appendChild(el("span", "remote-kicker", "EVENTS HANDLED"));
    this.eventsCountEl = el("span", "input-metric-val mono", "0");
    eventsTile.appendChild(this.eventsCountEl);

    const phonesTile = el("div", "input-metric-tile");
    phonesTile.appendChild(el("span", "remote-kicker", "CONNECTED PHONES"));
    this.onlineCountEl = el("span", "input-metric-val mono", "0");
    phonesTile.appendChild(this.onlineCountEl);

    const guardTile = el("div", "input-metric-tile");
    guardTile.appendChild(el("span", "remote-kicker", "REPLAY GUARD"));
    guardTile.appendChild(el("span", "input-metric-val mono", "Seq + HMAC"));

    metricsRow.appendChild(eventsTile);
    metricsRow.appendChild(phonesTile);
    metricsRow.appendChild(guardTile);
    receiverCard.appendChild(metricsRow);

    this.element.appendChild(receiverCard);

    // Right Card: Quick Movie Hotkeys & Monitor
    const hotkeysCard = el("div", "remote-card glass-panel");
    const rightHeader = el("div", "remote-card-header");
    rightHeader.appendChild(
      el("h2", "remote-card-title", "Quick Movie Hotkeys & Monitor"),
    );
    rightHeader.appendChild(el("span", "status-pill muted", "Player-Aware"));
    hotkeysCard.appendChild(rightHeader);

    hotkeysCard.appendChild(
      el(
        "p",
        "remote-card-sub",
        "Automatically maps to PotPlayer, MPC-HC/BE, VLC, MPV, and browser video shortcuts.",
      ),
    );

    const hotkeyGrid = el("div", "input-hotkeys-grid");
    for (const hk of HOTKEYS) {
      const btn = el(
        "button",
        `btn input-hotkey-btn${hk.danger ? " danger" : ""}`,
        hk.label,
      );
      btn.type = "button";
      btn.addEventListener("click", () => {
        void this.cb.onTriggerHotkey(hk.id);
      });
      hotkeyGrid.appendChild(btn);
    }
    hotkeysCard.appendChild(hotkeyGrid);

    const keymapBox = el("div", "remote-inset");
    keymapBox.appendChild(el("span", "remote-kicker", "KEY MAP SUMMARY"));
    keymapBox.appendChild(
      el(
        "pre",
        "input-keymap mono",
        "Fullscreen: Enter (PotPlayer) · Alt+Enter (MPC) · F (VLC/MPV/Browser)\n" +
          "Subtitles:  L (PotPlayer) · S (MPC) · V (VLC) · J (MPV) · C (Browser)\n" +
          "Audio:      Alt+A (PotPlayer) · A (MPC) · B (VLC) · Shift+3 (MPV)",
      ),
    );
    hotkeysCard.appendChild(keymapBox);

    this.element.appendChild(hotkeysCard);
    this.render();
  }

  setSnapshot(snapshot: InputSnapshot): void {
    this.snapshot = snapshot;
    this.render();
  }

  setOnlineCount(count: number): void {
    this.onlineCount = Math.max(0, count);
    this.onlineCountEl.textContent = String(this.onlineCount);
  }

  private render(): void {
    const isUdp =
      this.snapshot.transportMode === "udpFastPath" &&
      this.snapshot.udpPort !== null;
    this.transportPill.className = `status-pill ${isUdp ? "success" : "warning"} mono`;
    this.transportPill.textContent = isUdp
      ? `UDP :${this.snapshot.udpPort} · HMAC-SHA256`
      : "TLS WSS Fallback";
    this.lastEventEl.textContent = this.snapshot.lastEventSummary || "Ready";
    this.eventsCountEl.textContent = String(this.snapshot.eventsHandledCount);
    this.onlineCountEl.textContent = String(this.onlineCount);
  }
}
