import type {
  CustomMacro,
  InputMovieHotkey,
  InputSnapshot,
  MacroAction,
  MacroModifier,
  SystemMacroKind,
} from "../../ipc/tauri_bridge";

export interface InputPanelCallbacks {
  onTriggerHotkey: (hotkey: InputMovieHotkey) => Promise<void>;
  onTriggerMacro: (macroId: string) => Promise<void>;
  onUpsertMacro: (macroDef: CustomMacro) => Promise<void>;
  onDeleteMacro: (macroId: string) => Promise<void>;
  onResetDefaultMacros: () => Promise<void>;
  onPickMacroExecutable: () => Promise<string | null>;
}

const MACRO_ICONS = [
  "bolt",
  "lock",
  "crop",
  "monitor",
  "desktop",
  "power",
  "terminal",
  "mic_off",
  "screenshot",
  "globe",
  "rocket",
  "play",
  "mute",
  "folder",
  "code",
];

const MACRO_ACCENTS = ["signal", "emerald", "cyan", "amber", "danger", "neutral"];

const MACRO_KEYS: Array<{ vk: number; label: string }> = [
  { vk: 0x41, label: "A" }, { vk: 0x42, label: "B" }, { vk: 0x43, label: "C" },
  { vk: 0x44, label: "D" }, { vk: 0x45, label: "E" }, { vk: 0x46, label: "F" },
  { vk: 0x47, label: "G" }, { vk: 0x48, label: "H" }, { vk: 0x49, label: "I" },
  { vk: 0x4a, label: "J" }, { vk: 0x4b, label: "K" }, { vk: 0x4c, label: "L" },
  { vk: 0x4d, label: "M" }, { vk: 0x4e, label: "N" }, { vk: 0x4f, label: "O" },
  { vk: 0x50, label: "P" }, { vk: 0x51, label: "Q" }, { vk: 0x52, label: "R" },
  { vk: 0x53, label: "S" }, { vk: 0x54, label: "T" }, { vk: 0x55, label: "U" },
  { vk: 0x56, label: "V" }, { vk: 0x57, label: "W" }, { vk: 0x58, label: "X" },
  { vk: 0x59, label: "Y" }, { vk: 0x5a, label: "Z" },
  { vk: 0x30, label: "0" }, { vk: 0x31, label: "1" }, { vk: 0x32, label: "2" },
  { vk: 0x33, label: "3" }, { vk: 0x34, label: "4" }, { vk: 0x35, label: "5" },
  { vk: 0x36, label: "6" }, { vk: 0x37, label: "7" }, { vk: 0x38, label: "8" },
  { vk: 0x39, label: "9" },
  { vk: 0x70, label: "F1" }, { vk: 0x71, label: "F2" }, { vk: 0x72, label: "F3" },
  { vk: 0x73, label: "F4" }, { vk: 0x74, label: "F5" }, { vk: 0x75, label: "F6" },
  { vk: 0x76, label: "F7" }, { vk: 0x77, label: "F8" }, { vk: 0x78, label: "F9" },
  { vk: 0x79, label: "F10" }, { vk: 0x7a, label: "F11" }, { vk: 0x7b, label: "F12" },
  { vk: 0x0d, label: "Enter" }, { vk: 0x08, label: "Backspace" },
  { vk: 0x2e, label: "Delete" }, { vk: 0x20, label: "Space" },
  { vk: 0x1b, label: "Esc" }, { vk: 0x09, label: "Tab" },
  { vk: 0x24, label: "Home" }, { vk: 0x23, label: "End" },
  { vk: 0x21, label: "PgUp" }, { vk: 0x22, label: "PgDn" },
  { vk: 0x25, label: "Left" }, { vk: 0x26, label: "Up" },
  { vk: 0x27, label: "Right" }, { vk: 0x28, label: "Down" },
  { vk: 0x2c, label: "PrtSc" }, { vk: 0xad, label: "Mute" },
  { vk: 0xb3, label: "Play/Pause" },
];

const SYSTEM_ACTIONS: Array<{ id: SystemMacroKind; label: string }> = [
  { id: "lockPc", label: "Lock PC" },
  { id: "screenOff", label: "Monitor Off" },
  { id: "wakeScreen", label: "Wake Screen (Monitor On)" },
  { id: "toggleMute", label: "Toggle Mute" },
  { id: "snippingTool", label: "Snipping Tool (Win+Shift+S)" },
  { id: "displaySwitch", label: "Display Switch (Win+P)" },
  { id: "taskManager", label: "Task Manager (Ctrl+Shift+Esc)" },
];

function summarizeMacroAction(action: MacroAction): string {
  switch (action.kind) {
    case "keyChord":
      return [...action.modifiers.map((m) => m[0].toUpperCase() + m.slice(1)), action.keyLabel].join("+");
    case "launchApp": {
      const parts = action.exePath.split(/[/\\]/);
      const base = parts[parts.length - 1] ?? "App";
      return `Launch · ${base.replace(/\.(exe|lnk)$/i, "")}`;
    }
    case "openUrl":
      return "Open Link";
    case "systemAction": {
      const found = SYSTEM_ACTIONS.find((s) => s.id === action.action);
      return found?.label ?? "System Action";
    }
  }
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

const HOTKEYS: Array<{
  id: InputMovieHotkey;
  label: string;
  danger?: boolean;
  primary?: boolean;
}> = [
  { id: "screen_wake", label: "Wake Screen", primary: true },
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
  private readonly macroGridEl: HTMLDivElement;
  private modalEl: HTMLDivElement | null = null;

  private snapshot: InputSnapshot = {
    transportMode: "wssFallback",
    udpPort: null,
    eventsHandledCount: 0,
    lastEventSummary: "Ready",
    macros: [],
  };
  private onlineCount = 0;

  constructor(callbacks: InputPanelCallbacks) {
    this.cb = callbacks;
    this.element = el("div", "input-panel-stack");
    const topGrid = el("div", "remote-grid");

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

    topGrid.appendChild(receiverCard);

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
        `btn input-hotkey-btn${hk.danger ? " danger" : hk.primary ? " btn-pearl" : ""}`,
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
          "Audio:      Alt+A (PotPlayer) · A (MPC) · B (VLC) · Shift+3 (MPV)\n" +
          "Display:    Wake Screen (SC_MONITORPOWER -1 + jiggle) · Screen Off (2)",
      ),
    );
    hotkeysCard.appendChild(keymapBox);

    topGrid.appendChild(hotkeysCard);
    this.element.appendChild(topGrid);

    // Full-width Custom Macro Deck card
    const deckCard = el("div", "remote-card glass-panel macro-deck-card");
    const deckHeader = el("div", "remote-card-header");
    const deckTitles = el("div");
    deckTitles.appendChild(el("h2", "remote-card-title", "Custom Macro Deck"));
    deckTitles.appendChild(
      el(
        "p",
        "remote-card-sub",
        "PC-owned DPAPI-persisted tiles synced read-only to Android (triggered by ID only).",
      ),
    );
    deckHeader.appendChild(deckTitles);

    const deckActions = el("div", "macro-deck-header-actions");
    const resetBtn = el("button", "btn btn-sm", "Reset Defaults");
    resetBtn.type = "button";
    resetBtn.addEventListener("click", () => {
      void this.cb.onResetDefaultMacros();
    });
    const addBtn = el("button", "btn btn-sm btn-pearl", "+ Add Macro");
    addBtn.type = "button";
    addBtn.addEventListener("click", () => this.openMacroModal());
    deckActions.appendChild(resetBtn);
    deckActions.appendChild(addBtn);
    deckHeader.appendChild(deckActions);
    deckCard.appendChild(deckHeader);

    this.macroGridEl = el("div", "macro-deck-grid");
    deckCard.appendChild(this.macroGridEl);
    this.element.appendChild(deckCard);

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
    this.renderMacros();
  }

  private renderMacros(): void {
    const macros = this.snapshot.macros ?? [];
    if (macros.length === 0) {
      this.macroGridEl.replaceChildren(
        el(
          "div",
          "hud-empty",
          "No custom macros yet. Click + Add Macro or Reset Defaults.",
        ),
      );
      return;
    }

    const tiles = macros.map((macro) => {
      const tile = el("div", `macro-tile accent-${macro.accent || "neutral"}`);
      const triggerBtn = el("button", "macro-tile-trigger");
      triggerBtn.type = "button";
      triggerBtn.setAttribute("aria-label", `Run macro ${macro.label}`);
      triggerBtn.appendChild(el("span", "macro-tile-dot"));
      const textWrap = el("span", "macro-tile-text");
      textWrap.appendChild(el("span", "macro-tile-label", macro.label));
      textWrap.appendChild(
        el("span", "macro-tile-summary mono", summarizeMacroAction(macro.action)),
      );
      triggerBtn.appendChild(textWrap);
      triggerBtn.addEventListener("click", () => {
        void this.cb.onTriggerMacro(macro.id);
      });

      const tools = el("div", "macro-tile-tools");
      const editBtn = el("button", "btn btn-sm macro-tool-btn", "✎");
      editBtn.type = "button";
      editBtn.title = "Edit macro";
      editBtn.setAttribute("aria-label", `Edit macro ${macro.label}`);
      editBtn.addEventListener("click", () => this.openMacroModal(macro));

      const delBtn = el("button", "btn btn-sm macro-tool-btn btn-ghost-danger", "✕");
      delBtn.type = "button";
      delBtn.title = "Delete macro";
      delBtn.setAttribute("aria-label", `Delete macro ${macro.label}`);
      delBtn.addEventListener("click", () => {
        void this.cb.onDeleteMacro(macro.id);
      });

      tools.appendChild(editBtn);
      tools.appendChild(delBtn);
      tile.appendChild(triggerBtn);
      tile.appendChild(tools);
      return tile;
    });

    this.macroGridEl.replaceChildren(...tiles);
  }

  private closeModal(): void {
    if (this.modalEl) {
      this.modalEl.remove();
      this.modalEl = null;
    }
  }

  private openMacroModal(existing?: CustomMacro): void {
    this.closeModal();
    const backdrop = el("div", "modal-backdrop");
    const card = el("div", "modal-card glass-panel");
    card.appendChild(el("h3", undefined, existing ? "Edit Custom Macro" : "Add Custom Macro"));

    const labelInput = el("input", "remote-modal-input");
    labelInput.type = "text";
    labelInput.placeholder = "Tile label (e.g. Open Terminal)";
    labelInput.value = existing?.label ?? "";
    card.appendChild(labelInput);

    const styleRow = el("div", "macro-modal-row");
    const iconSelect = el("select", "remote-modal-input");
    for (const ic of MACRO_ICONS) {
      const opt = el("option", undefined, ic);
      opt.value = ic;
      iconSelect.appendChild(opt);
    }
    iconSelect.value = existing?.icon ?? "bolt";
    const accentSelect = el("select", "remote-modal-input");
    for (const ac of MACRO_ACCENTS) {
      const opt = el("option", undefined, ac);
      opt.value = ac;
      accentSelect.appendChild(opt);
    }
    accentSelect.value = existing?.accent ?? "signal";
    styleRow.appendChild(iconSelect);
    styleRow.appendChild(accentSelect);
    card.appendChild(styleRow);

    const kindSelect = el("select", "remote-modal-input");
    for (const [val, label] of [
      ["keyChord", "Key Chord"],
      ["launchApp", "Launch App (.exe / .lnk)"],
      ["openUrl", "Open URL (http / https)"],
      ["systemAction", "System Action"],
    ] as const) {
      const opt = el("option", undefined, label);
      opt.value = val;
      kindSelect.appendChild(opt);
    }
    kindSelect.value = existing?.action.kind ?? "keyChord";
    card.appendChild(kindSelect);

    const detailWrap = el("div", "macro-detail-wrap");
    card.appendChild(detailWrap);

    const modSet = new Set<MacroModifier>(
      existing?.action.kind === "keyChord" ? existing.action.modifiers : ["ctrl"],
    );
    const keySelect = el("select", "remote-modal-input mono");
    for (const k of MACRO_KEYS) {
      const opt = el("option", undefined, k.label);
      opt.value = String(k.vk);
      keySelect.appendChild(opt);
    }
    keySelect.value = String(
      existing?.action.kind === "keyChord" ? existing.action.virtualKey : 0x54,
    );

    const exeInput = el("input", "remote-modal-input mono");
    exeInput.type = "text";
    exeInput.placeholder = "C:\\Path\\To\\App.exe";
    exeInput.value = existing?.action.kind === "launchApp" ? existing.action.exePath : "";

    const urlInput = el("input", "remote-modal-input mono");
    urlInput.type = "url";
    urlInput.placeholder = "https://example.com";
    urlInput.value = existing?.action.kind === "openUrl" ? existing.action.url : "";

    const sysSelect = el("select", "remote-modal-input");
    for (const sa of SYSTEM_ACTIONS) {
      const opt = el("option", undefined, sa.label);
      opt.value = sa.id;
      sysSelect.appendChild(opt);
    }
    sysSelect.value =
      existing?.action.kind === "systemAction" ? existing.action.action : "lockPc";

    const renderDetail = (): void => {
      const kind = kindSelect.value;
      if (kind === "keyChord") {
        const modRow = el("div", "macro-mod-row");
        for (const mod of ["ctrl", "shift", "alt", "win"] as MacroModifier[]) {
          const btn = el(
            "button",
            `cont-chip${modSet.has(mod) ? " active" : ""}`,
            mod[0].toUpperCase() + mod.slice(1),
          );
          btn.type = "button";
          btn.addEventListener("click", () => {
            if (modSet.has(mod)) modSet.delete(mod);
            else modSet.add(mod);
            btn.classList.toggle("active", modSet.has(mod));
          });
          modRow.appendChild(btn);
        }
        detailWrap.replaceChildren(modRow, keySelect);
      } else if (kind === "launchApp") {
        const row = el("div", "mesh-dir-row");
        const pickBtn = el("button", "btn btn-sm", "Browse…");
        pickBtn.type = "button";
        pickBtn.addEventListener("click", () => {
          void this.cb.onPickMacroExecutable().then((p) => {
            if (p) exeInput.value = p;
          });
        });
        row.appendChild(exeInput);
        row.appendChild(pickBtn);
        detailWrap.replaceChildren(row);
      } else if (kind === "openUrl") {
        detailWrap.replaceChildren(urlInput);
      } else {
        detailWrap.replaceChildren(sysSelect);
      }
    };
    kindSelect.addEventListener("change", renderDetail);
    renderDetail();

    const errEl = el("div", "hud-modal-error");
    errEl.style.display = "none";
    card.appendChild(errEl);

    const actions = el("div", "modal-actions");
    const cancelBtn = el("button", "btn btn-sm", "Cancel");
    cancelBtn.type = "button";
    cancelBtn.addEventListener("click", () => this.closeModal());

    const saveBtn = el("button", "btn btn-sm btn-pearl", "Save Macro");
    saveBtn.type = "button";
    saveBtn.addEventListener("click", () => {
      const label = labelInput.value.trim();
      if (!label) {
        errEl.textContent = "Enter a label for the macro tile.";
        errEl.style.display = "block";
        return;
      }
      const kind = kindSelect.value;
      let action: MacroAction;
      if (kind === "keyChord") {
        const vk = Number.parseInt(keySelect.value, 10);
        const keyDef = MACRO_KEYS.find((k) => k.vk === vk) ?? MACRO_KEYS[0];
        action = {
          kind: "keyChord",
          virtualKey: keyDef.vk,
          modifiers: Array.from(modSet),
          keyLabel: keyDef.label,
        };
      } else if (kind === "launchApp") {
        const exePath = exeInput.value.trim();
        if (!exePath) {
          errEl.textContent = "Select an .exe or .lnk file.";
          errEl.style.display = "block";
          return;
        }
        action = { kind: "launchApp", exePath, args: [] };
      } else if (kind === "openUrl") {
        const url = urlInput.value.trim();
        if (!/^https?:\/\//i.test(url)) {
          errEl.textContent = "URL must start with http:// or https://.";
          errEl.style.display = "block";
          return;
        }
        action = { kind: "openUrl", url };
      } else {
        action = {
          kind: "systemAction",
          action: sysSelect.value as SystemMacroKind,
        };
      }

      const id =
        existing?.id ??
        `macro-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 6)}`;
      this.closeModal();
      void this.cb.onUpsertMacro({
        id,
        label,
        icon: iconSelect.value,
        accent: accentSelect.value,
        action,
      });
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
    labelInput.focus();
  }
}
