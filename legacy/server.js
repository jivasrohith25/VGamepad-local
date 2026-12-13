const fs = require("fs");
const os = require("os");
const path = require("path");
const http = require("http");
const dgram = require("dgram");
const WebSocket = require("ws");
const QRCode = require("qrcode");

const WS_PORT = 3000;
const UDP_PORT = 3001;
const HTTP_PORT = 3002;
const MAX_LOG = 500;
const MIN_BUTTON_HOLD_MS = 35;
const DROP_NOTICE_INTERVAL_MS = 750;
const LAYOUT_PATH = path.join(__dirname, "layouts.json");
const LAYOUT_PROFILE_PATH = path.join(__dirname, "layout_profiles.json");
const MAX_PLAYERS = 6;

const SLOT_COLORS = {
  1: "#d4af37",
  2: "#3a86ff",
  3: "#ef233c",
  4: "#2a9d8f",
  5: "#8a2be2",
  6: "#ff8c00"
};

const BUTTONS = [
  "UP",
  "DOWN",
  "LEFT",
  "RIGHT",
  "A",
  "B",
  "X",
  "Y",
  "LB",
  "RB",
  "LT",
  "RT",
  "START",
  "BACK",
  "SELECT",
  "LS",
  "RS",
  "TAUNT"
];

const LAYOUT_KEYS = [
  "LT",
  "LB",
  "RT",
  "RB",
  "TAUNT",
  "BACK",
  "START",
  "X",
  "Y",
  "B",
  "A",
  "LEFT_STICK",
  "RIGHT_STICK",
  "UP",
  "DOWN",
  "LEFT",
  "RIGHT",
  "LS",
  "RS"
];

const MOTION_DEFAULTS = { sensitivity: 28, deadzone: 2.5 };

const fileMap = {
  "": "controller.html",
  "index": "controller.html",
  "index.html": "controller.html",
  "controller": "controller.html",
  "controller.html": "controller.html",
  "dashboard": "dashboard.html",
  "dashboard.html": "dashboard.html",
  "sw.js": "sw.js",
  "manifest.json": "manifest.json"
};

const state = {
  players: {},
  logs: [],
  layouts: {},
  layoutProfiles: {},
  dashboards: new Set(),
  pressStartedAt: {},
  pendingReleases: {},
  batchButtons: {},
  lastDropNoticeAt: {},
  gamepadBackend: "none",
  gamepadReadyCount: 0
};

loadLayouts();
loadLayoutProfiles();

for (let slot = 1; slot <= MAX_PLAYERS; slot += 1) {
  state.players[slot] = {
    slot,
    name: `Player ${slot}`,
    color: SLOT_COLORS[slot],
    mode: "TOUCH",
    ping: null,
    connected: false,
    inputCount: 0,
    droppedInputCount: 0,
    padReady: false,
    padBackend: "none",
    layout: getLayoutForSlot(slot),
    ws: null,
    lastHeartbeatTs: 0
  };

  state.pressStartedAt[slot] = {};
  state.pendingReleases[slot] = {};
  state.batchButtons[slot] = {};
  state.lastDropNoticeAt[slot] = 0;
}

let gamepadOutput = createNoopGamepadOutput();

const httpServer = http.createServer((req, res) => {
  const requestUrl = new URL(req.url || "/", `http://127.0.0.1:${HTTP_PORT}`);
  const requestPath = decodeURIComponent(requestUrl.pathname || "/");
  const key = requestPath.replace(/^\/+/, "").replace(/\/+$/, "").toLowerCase();

  if (key === "pair" || key === "pair.json") {
    const info = buildConnectionInfo(parseHost(req.headers && req.headers.host));
    res.writeHead(200, {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store"
    });
    res.end(JSON.stringify({ type: "pair_info", ...info }));
    return;
  }

  if (key === "pair-qr.svg") {
    const info = buildConnectionInfo(parseHost(req.headers && req.headers.host));
    const target = String(requestUrl.searchParams.get("target") || "controller").toLowerCase() === "dashboard"
      ? info.dashboardUrl
      : info.controllerUrl;

    QRCode.toString(target, { type: "svg", width: 280, margin: 1 }, (err, svg) => {
      if (err) {
        res.writeHead(500, { "Content-Type": "text/plain" });
        res.end("Unable to generate QR");
        return;
      }
      res.writeHead(200, {
        "Content-Type": "image/svg+xml; charset=utf-8",
        "Cache-Control": "no-store"
      });
      res.end(svg);
    });
    return;
  }

  const mapped = fileMap[key];

  if (!mapped) {
    res.writeHead(404, { "Content-Type": "text/plain" });
    res.end("Not found");
    return;
  }

  const fullPath = path.join(__dirname, mapped);
  fs.readFile(fullPath, (err, data) => {
    if (err) {
      res.writeHead(500, { "Content-Type": "text/plain" });
      res.end("Unable to load file");
      return;
    }
    res.writeHead(200, { "Content-Type": mapped.endsWith(".html") ? "text/html; charset=utf-8" : "text/plain" });
    res.end(data);
  });
});

let wss;
try {
  wss = new WebSocket.Server({ port: WS_PORT });
} catch (err) {
  console.error(`[startup] failed to bind websocket on ${WS_PORT}: ${err.message}`);
  process.exit(1);
}

wss.on("error", (err) => {
  console.error(`[startup] websocket error on ${WS_PORT}: ${err.message}`);
  shutdown("websocket startup error");
  process.exit(1);
});

wss.on("listening", () => {
  initializeGamepadOutput();
});

wss.on("connection", (ws, req) => {
  ws.meta = { role: "unknown", slot: null };
  const connection = buildConnectionInfo(parseHost(req && req.headers && req.headers.host));
  send(ws, {
    type: "welcome",
    wsPort: WS_PORT,
    udpPort: UDP_PORT,
    httpPort: HTTP_PORT,
    connection,
    serverTime: Date.now(),
    gamepad: {
      backend: state.gamepadBackend,
      readyCount: state.gamepadReadyCount,
      maxPlayers: MAX_PLAYERS
    },
    players: buildPlayersSnapshot(),
    layoutProfiles: getLayoutProfileList(),
    layoutKeys: LAYOUT_KEYS
  });

  ws.on("message", (raw) => {
    const msg = safeJson(raw);
    if (!msg || typeof msg !== "object") {
      return;
    }
    handleMessage(ws, msg);
  });

  ws.on("close", () => {
    handleSocketClose(ws);
  });

  ws.on("error", () => {
    handleSocketClose(ws);
  });
});

let shuttingDown = false;
function shutdown(reason) {
  if (shuttingDown) {
    return;
  }
  shuttingDown = true;
  try {
    gamepadOutput.disconnectAll();
  } catch (_) {
  }
  if (reason) {
    console.log(`[shutdown] ${reason}`);
  }
}

process.on("SIGINT", () => {
  shutdown("SIGINT");
  process.exit(0);
});

process.on("SIGTERM", () => {
  shutdown("SIGTERM");
  process.exit(0);
});

process.on("exit", () => {
  shutdown("process exit");
});

const udpServer = dgram.createSocket("udp4");
udpServer.on("message", (buffer) => {
  const msg = safeJson(buffer.toString("utf8"));
  if (!msg || typeof msg !== "object") {
    return;
  }
  if (msg.type === "input") {
    processInputMessage(msg, "udp");
  }
});
udpServer.bind(UDP_PORT);

setInterval(() => {
  const now = Date.now();
  for (let slot = 1; slot <= MAX_PLAYERS; slot += 1) {
    const player = state.players[slot];
    if (player.connected && player.ws && player.ws.readyState === WebSocket.OPEN) {
      player.lastHeartbeatTs = now;
      send(player.ws, { type: "heartbeat", ts: now, slot });
    }
  }
}, 2000);

setInterval(() => {
  broadcastLobby();
}, 2000);

httpServer.listen(HTTP_PORT, () => {
  const connection = buildConnectionInfo();
  const localIp = connection.host;
  const allIps = connection.hosts;
  console.log("========================================");
  console.log(`WebSocket: ws://${localIp}:${WS_PORT}`);
  console.log(`UDP: ${localIp}:${UDP_PORT}`);
  console.log(`Phone URL: ${connection.controllerUrl}`);
  console.log(`Dashboard URL: ${connection.dashboardUrl}`);
  console.log(`Pair JSON: http://${localIp}:${HTTP_PORT}/pair.json`);
  console.log(`Pair QR: http://${localIp}:${HTTP_PORT}/pair-qr.svg`);
  if (allIps.length > 1) {
    console.log("Other LAN IPs detected:");
    for (const ip of allIps) {
      if (ip !== localIp) {
        console.log(`- http://${ip}:${HTTP_PORT}/controller?host=${encodeURIComponent(ip)}&auto=1`);
      }
    }
  }
  console.log("========================================");
});

function handleMessage(ws, msg) {
  if (msg.type === "hello") {
    ws.meta.role = msg.role === "dashboard" ? "dashboard" : "phone";
    if (ws.meta.role === "dashboard") {
      state.dashboards.add(ws);
      sendStateToDashboard(ws);
    }
    return;
  }

  if (msg.type === "join") {
    const slot = Number(msg.slot);
    if (!Number.isInteger(slot) || slot < 1 || slot > MAX_PLAYERS) {
      send(ws, { type: "error", message: "Invalid slot" });
      return;
    }

    if (!canDispatchForSlot(slot)) {
      send(ws, {
        type: "error",
        message: `P${slot} virtual Xbox controller is not ready.`,
        slot
      });
      send(ws, {
        type: "pad_status",
        backend: state.gamepadBackend,
        readyCount: state.gamepadReadyCount,
        players: buildPlayersSnapshot()
      });
      return;
    }

    const player = state.players[slot];
    if (player.ws && player.ws !== ws && player.ws.readyState === WebSocket.OPEN) {
      send(player.ws, { type: "force_disconnect", reason: "Slot claimed by another device" });
      player.ws.close();
    }

    ws.meta.role = "phone";
    ws.meta.slot = slot;
    player.ws = ws;
    player.connected = true;
    player.mode = msg.mode === "MOTION" ? "MOTION" : "TOUCH";
    player.name = sanitizeName(msg.name || `Player ${slot}`);

    send(ws, {
      type: "joined",
      slot,
      color: player.color,
      mode: player.mode,
      layout: player.layout,
      players: buildPlayersSnapshot()
    });


    send(ws, { type: "layout_update", slot, layout: player.layout });
    send(ws, { type: "layout_profiles", profiles: getLayoutProfileList() });

    broadcastLobby();
    return;
  }

  if (msg.type === "leave") {
    handleSocketClose(ws);
    return;
  }

  if (msg.type === "heartbeat_ack") {
    const slot = ws.meta.slot;
    if (slot && state.players[slot]) {
      const player = state.players[slot];
      if (Number.isFinite(msg.ts)) {
        player.ping = Math.max(0, Date.now() - Number(msg.ts));
      }
    }
    return;
  }

  if (msg.type === "input") {
    processInputMessage(msg, "ws", ws);
    return;
  }

  if (msg.type === "axis") {
    processAxisMessage(msg, "ws", ws);
    return;
  }

  if (msg.type === "batch") {
    processBatchMessage(msg, "ws", ws);
    return;
  }

  if (msg.type === "state_request") {
    if (ws.meta.role === "dashboard") {
      sendStateToDashboard(ws);
    } else {
      send(ws, { type: "lobby_update", players: buildPlayersSnapshot() });
    }
    return;
  }



  if (msg.type === "layout_save") {
    const slot = Number(msg.slot || ws.meta.slot);
    if (!Number.isInteger(slot) || slot < 1 || slot > MAX_PLAYERS) {
      send(ws, { type: "error", message: "Invalid layout slot" });
      return;
    }
    if (ws.meta.role !== "dashboard" && !isAuthorizedWsSlot(ws, slot)) {
      send(ws, { type: "error", message: "Unauthorized slot access" });
      return;
    }

    const layout = sanitizeLayout(msg.layout);
    state.players[slot].layout = layout;
    state.layouts[String(slot)] = layout;
    saveLayouts();

    if (state.players[slot].ws) {
      send(state.players[slot].ws, { type: "layout_update", slot, layout });
    }
    send(ws, { type: "layout_saved", slot });
    broadcastDashboards({ type: "layout_update", slot, layout });
    return;
  }

  if (msg.type === "layout_profile_save") {
    const slot = Number(msg.slot || ws.meta.slot);
    const profileName = sanitizeProfileName(msg.name);
    if (!profileName) {
      send(ws, { type: "error", message: "Layout profile name required" });
      return;
    }
    if (!Number.isInteger(slot) || slot < 1 || slot > MAX_PLAYERS) {
      send(ws, { type: "error", message: "Invalid layout profile slot" });
      return;
    }
    if (ws.meta.role !== "dashboard" && !isAuthorizedWsSlot(ws, slot)) {
      send(ws, { type: "error", message: "Unauthorized slot access" });
      return;
    }

    const layout = sanitizeLayout(msg.layout || state.players[slot].layout);
    const owner = sanitizeName(state.players[slot].name || `Player ${slot}`);
    const id = `${owner}::${profileName}`;
    state.layoutProfiles[id] = {
      id,
      name: profileName,
      owner,
      layout,
      updatedAt: Date.now()
    };
    saveLayoutProfiles();
    send(ws, { type: "layout_profile_saved", id, name: profileName, owner });
    broadcastLayoutProfiles();
    return;
  }

  if (msg.type === "layout_profile_load") {
    const slot = Number(msg.slot || ws.meta.slot);
    const profileId = String(msg.id || "").trim();
    const profileName = sanitizeProfileName(msg.name);

    if (!Number.isInteger(slot) || slot < 1 || slot > MAX_PLAYERS) {
      send(ws, { type: "error", message: "Invalid layout profile slot" });
      return;
    }
    if (ws.meta.role !== "dashboard" && !isAuthorizedWsSlot(ws, slot)) {
      send(ws, { type: "error", message: "Unauthorized slot access" });
      return;
    }

    let selected = null;
    if (profileId && state.layoutProfiles[profileId]) {
      selected = state.layoutProfiles[profileId];
    } else if (profileName) {
      for (const candidate of Object.values(state.layoutProfiles)) {
        if (candidate && candidate.name === profileName) {
          selected = candidate;
          break;
        }
      }
    }

    if (!selected) {
      send(ws, { type: "error", message: "Layout profile not found" });
      return;
    }

    const layout = sanitizeLayout(selected.layout);
    state.players[slot].layout = layout;
    state.layouts[String(slot)] = layout;
    saveLayouts();
    if (state.players[slot].ws) {
      send(state.players[slot].ws, { type: "layout_update", slot, layout });
    }
    send(ws, {
      type: "layout_profile_loaded",
      id: selected.id,
      name: selected.name,
      owner: selected.owner,
      slot
    });
    broadcastDashboards({ type: "layout_update", slot, layout });
    return;
  }
}

function handleSocketClose(ws) {
  if (ws.meta && ws.meta.role === "dashboard") {
    state.dashboards.delete(ws);
  }

  if (ws.meta && ws.meta.slot) {
    const slot = ws.meta.slot;
    const player = state.players[slot];
    if (player && player.ws === ws) {
      player.ws = null;
      player.connected = false;
      player.ping = null;
      clearPendingReleases(slot);
      state.batchButtons[slot] = {};
      gamepadOutput.reset(slot);
    }
    ws.meta.slot = null;
    broadcastLobby();
  }
}

function processInputMessage(msg, source, ws) {
  const slot = Number(msg.slot);
  const rawBtn = String(msg.btn || "").toUpperCase();
  const btn = rawBtn === "SELECT" ? "BACK" : rawBtn;
  const press = Boolean(msg.press);
  const ts = Number.isFinite(Number(msg.ts)) ? Number(msg.ts) : Date.now();

  if (!Number.isInteger(slot) || slot < 1 || slot > MAX_PLAYERS || !BUTTONS.includes(btn)) {
    return;
  }

  if (ws && !isAuthorizedWsSlot(ws, slot)) {
    return;
  }

  const player = state.players[slot];
  player.inputCount += 1;

  const logEntry = {
    ts,
    slot,
    btn,
    press,
    source
  };
  state.logs.push(logEntry);
  if (state.logs.length > MAX_LOG) {
    state.logs.shift();
  }

  if (!canDispatchForSlot(slot)) {
    notifyDroppedInput(slot, source, "button", btn);
    return;
  }

  dispatchButtonWithMinHold(slot, btn, press);

  broadcastDashboards({ type: "input_event", event: logEntry });
  broadcastLobby();
}

function dispatchButtonWithMinHold(slot, btn, press) {
  if (!canDispatchForSlot(slot)) {
    return;
  }

  if (!state.pendingReleases[slot]) {
    state.pendingReleases[slot] = {};
  }
  if (!state.pressStartedAt[slot]) {
    state.pressStartedAt[slot] = {};
  }

  const pending = state.pendingReleases[slot][btn];
  if (pending) {
    clearTimeout(pending);
    delete state.pendingReleases[slot][btn];
  }

  if (press) {
    state.pressStartedAt[slot][btn] = Date.now();
    gamepadOutput.button(slot, btn, true);
    return;
  }

  const startedAt = Number(state.pressStartedAt[slot][btn]) || 0;
  delete state.pressStartedAt[slot][btn];
  const elapsed = startedAt > 0 ? Date.now() - startedAt : MIN_BUTTON_HOLD_MS;

  if (elapsed >= MIN_BUTTON_HOLD_MS) {
    gamepadOutput.button(slot, btn, false);
    return;
  }

  const delay = MIN_BUTTON_HOLD_MS - elapsed;
  state.pendingReleases[slot][btn] = setTimeout(() => {
    delete state.pendingReleases[slot][btn];
    gamepadOutput.button(slot, btn, false);
  }, delay);
}

function clearPendingReleases(slot) {
  if (!state.pendingReleases[slot]) {
    return;
  }

  for (const btn of Object.keys(state.pendingReleases[slot])) {
    const timer = state.pendingReleases[slot][btn];
    if (timer) {
      clearTimeout(timer);
    }
    delete state.pendingReleases[slot][btn];
  }

  state.pressStartedAt[slot] = {};
}

function processAxisMessage(msg, source = "ws", ws) {
  const slot = Number(msg.slot);
  if (!Number.isInteger(slot) || slot < 1 || slot > MAX_PLAYERS) {
    return;
  }

  if (ws && !isAuthorizedWsSlot(ws, slot)) {
    return;
  }

  if (!canDispatchForSlot(slot)) {
    notifyDroppedInput(slot, source, "axis", "STICKS");
    return;
  }

  const lx = normalizeStickAxis(msg.lx);
  const ly = normalizeStickAxis(msg.ly, true);
  const rx = normalizeStickAxis(msg.rx);
  const ry = normalizeStickAxis(msg.ry, true);

  gamepadOutput.axis(slot, lx, ly, rx, ry);
}

function processBatchMessage(msg, source, ws) {
  const slot = Number(msg.slot);
  if (!Number.isInteger(slot) || slot < 1 || slot > MAX_PLAYERS) {
    return;
  }

  if (ws && !isAuthorizedWsSlot(ws, slot)) {
    return;
  }

  const ts = Number.isFinite(Number(msg.ts)) ? Number(msg.ts) : Date.now();
  const nextButtons = {};
  const incomingButtons = Array.isArray(msg.btn) ? msg.btn : [];

  for (const raw of incomingButtons) {
    const normalized = String(raw || "").toUpperCase();
    const btn = normalized === "SELECT" ? "BACK" : normalized;
    if (BUTTONS.includes(btn)) {
      nextButtons[btn] = true;
    }
  }

  const prevButtons = state.batchButtons[slot] || {};

  for (const btn of Object.keys(nextButtons)) {
    if (!prevButtons[btn]) {
      processInputMessage({ slot, btn, press: true, ts }, source, ws);
    }
  }

  for (const btn of Object.keys(prevButtons)) {
    if (prevButtons[btn] && !nextButtons[btn]) {
      processInputMessage({ slot, btn, press: false, ts }, source, ws);
    }
  }

  state.batchButtons[slot] = nextButtons;

  processAxisMessage({
    slot,
    lx: msg.lx,
    ly: msg.ly,
    rx: msg.rx,
    ry: msg.ry,
    ts
  }, source, ws);
}

function isAuthorizedWsSlot(ws, slot) {
  if (!ws || !ws.meta) {
    return false;
  }
  return Number(ws.meta.slot) === Number(slot);
}

function canDispatchForSlot(slot) {
  return !!(state.players[slot] && gamepadOutput && gamepadOutput.supportsSlot(slot));
}

function notifyDroppedInput(slot, source, kind, control) {
  const player = state.players[slot];
  if (!player) {
    return;
  }

  player.droppedInputCount += 1;

  const now = Date.now();
  const last = Number(state.lastDropNoticeAt[slot]) || 0;
  if (now - last < DROP_NOTICE_INTERVAL_MS) {
    return;
  }

  state.lastDropNoticeAt[slot] = now;
  const reason = state.gamepadBackend === "none" ? "no_xbox_backend" : "slot_not_ready";
  const payload = {
    type: "input_drop",
    ts: now,
    slot,
    source,
    kind,
    control,
    reason,
    backend: state.gamepadBackend
  };

  const ws = player.ws;
  if (ws) {
    send(ws, payload);
  }
  broadcastDashboards(payload);
  broadcastLobby();
}

function normalizeStickAxis(value, invert = false) {
  const normalized = clamp(Number(value) || 0, -1, 1);
  return invert ? -normalized : normalized;
}



function createGamepadOutput() {
  const mapVGamepadButtons = {
    A: "BUTTON_A",
    B: "BUTTON_B",
    X: "BUTTON_X",
    Y: "BUTTON_Y",
    LB: "BUTTON_LEFT_SHOULDER",
    RB: "BUTTON_RIGHT_SHOULDER",
    START: "BUTTON_START",
    BACK: "BUTTON_BACK",
    SELECT: "BUTTON_BACK",
    LS: "BUTTON_LEFT_THUMB",
    RS: "BUTTON_RIGHT_THUMB",
    TAUNT: "BUTTON_GUIDE",
    UP: "BUTTON_DPAD_UP",
    DOWN: "BUTTON_DPAD_DOWN",
    LEFT: "BUTTON_DPAD_LEFT",
    RIGHT: "BUTTON_DPAD_RIGHT"
  };

  const mapVigemButtons = {
    A: "A",
    B: "B",
    X: "X",
    Y: "Y",
    LB: "LEFT_SHOULDER",
    RB: "RIGHT_SHOULDER",
    START: "START",
    BACK: "BACK",
    SELECT: "BACK",
    LS: "LEFT_THUMB",
    RS: "RIGHT_THUMB",
    TAUNT: "GUIDE"
  };

  let pads = {};

  try {
    const vgp = require("vgamepad");
    const maxPads = MAX_PLAYERS;
    for (let slot = 1; slot <= maxPads; slot += 1) {
      try {
        pads[slot] = new vgp.VX360Gamepad();
        console.log(`[gamepad] P${slot} virtual X360 gamepad created OK`);
      } catch (padErr) {
        console.log(`[gamepad] P${slot} virtual X360 gamepad FAILED: ${padErr.message}`);
      }
    }

    console.log(`[gamepad] using vgamepad module (${Object.keys(pads).length}/${maxPads} virtual pad slots)`);

    return {
      backend: "vgamepad",
      supportsSlot(slot) {
        return !!pads[slot];
      },
      button(slot, btn, press) {
        const gp = pads[slot];
        if (!gp) {
          return;
        }

        if (btn === "LT") {
          gp.updateAxis(vgp.GAMEPAD_AXIS.LEFT_TRIGGER, press ? 255 : 0);
          gp.update();
          return;
        }
        if (btn === "RT") {
          gp.updateAxis(vgp.GAMEPAD_AXIS.RIGHT_TRIGGER, press ? 255 : 0);
          gp.update();
          return;
        }

        let name = mapVGamepadButtons[btn];
        if (btn === "TAUNT" && (!name || !vgp.GAMEPAD_BUTTON[name])) {
          name = "BUTTON_RIGHT_THUMB";
        }

        if (!name || !vgp.GAMEPAD_BUTTON[name]) {
          return;
        }
        gp.updateButton(vgp.GAMEPAD_BUTTON[name], !!press);
        gp.update();
      },
      axis(slot, lx, ly, rx, ry) {
        const gp = pads[slot];
        if (!gp) {
          return;
        }
        const leftX = toXInputStickValue(lx);
        const leftY = toXInputStickValue(ly);
        const rightX = toXInputStickValue(rx);
        const rightY = toXInputStickValue(ry);
        gp.updateAxis(vgp.GAMEPAD_AXIS.LEFT_STICK_X, leftX);
        gp.updateAxis(vgp.GAMEPAD_AXIS.LEFT_STICK_Y, leftY);
        if (vgp.GAMEPAD_AXIS.RIGHT_STICK_X && vgp.GAMEPAD_AXIS.RIGHT_STICK_Y) {
          gp.updateAxis(vgp.GAMEPAD_AXIS.RIGHT_STICK_X, rightX);
          gp.updateAxis(vgp.GAMEPAD_AXIS.RIGHT_STICK_Y, rightY);
        }
        gp.update();
      },
      reset(slot) {
        const gp = pads[slot];
        if (!gp) {
          return;
        }
        for (const name of Object.values(mapVGamepadButtons)) {
          if (vgp.GAMEPAD_BUTTON[name]) {
            gp.updateButton(vgp.GAMEPAD_BUTTON[name], false);
          }
        }
        gp.updateAxis(vgp.GAMEPAD_AXIS.LEFT_TRIGGER, 0);
        gp.updateAxis(vgp.GAMEPAD_AXIS.RIGHT_TRIGGER, 0);
        gp.updateAxis(vgp.GAMEPAD_AXIS.LEFT_STICK_X, 0);
        gp.updateAxis(vgp.GAMEPAD_AXIS.LEFT_STICK_Y, 0);
        if (vgp.GAMEPAD_AXIS.RIGHT_STICK_X && vgp.GAMEPAD_AXIS.RIGHT_STICK_Y) {
          gp.updateAxis(vgp.GAMEPAD_AXIS.RIGHT_STICK_X, 0);
          gp.updateAxis(vgp.GAMEPAD_AXIS.RIGHT_STICK_Y, 0);
        }
        gp.update();
      },
      disconnectAll() {
        for (const slot of Object.keys(pads)) {
          try {
            this.reset(Number(slot));
          } catch (_) {
          }
        }
      }
    };
  } catch (err) {
    // fall through to vigemclient
  }

  try {
    const ViGEmClient = require("vigemclient");
    const client = new ViGEmClient();
    const connectError = client.connect();
    if (connectError) {
      throw connectError;
    }

    const maxPads = MAX_PLAYERS;
    for (let slot = 1; slot <= maxPads; slot += 1) {
      try {
        const pad = client.createX360Controller();
        const padConnectError = pad.connect();
        if (padConnectError) {
          throw padConnectError;
        }
        pad.updateMode = "manual";
        pads[slot] = pad;
        console.log(`[gamepad] P${slot} vigemclient X360 controller created OK`);
      } catch (padErr) {
        console.log(`[gamepad] P${slot} vigemclient X360 controller FAILED: ${padErr.message}`);
      }
    }

    console.log(`[gamepad] using vigemclient fallback (${Object.keys(pads).length}/${maxPads} virtual pad slots)`);

    const dpadState = {};
    for (let slot = 1; slot <= maxPads; slot += 1) {
      dpadState[slot] = { up: false, down: false, left: false, right: false };
    }

    const applyDpadState = (slot) => {
      const gp = pads[slot];
      const stateForSlot = dpadState[slot];
      if (!gp || !stateForSlot || !gp.axis) {
        return;
      }
      const vertical = stateForSlot.up && !stateForSlot.down ? -1 : stateForSlot.down && !stateForSlot.up ? 1 : 0;
      const horizontal = stateForSlot.left && !stateForSlot.right ? -1 : stateForSlot.right && !stateForSlot.left ? 1 : 0;
      if (gp.axis.dpadVert) {
        gp.axis.dpadVert.setValue(vertical);
      }
      if (gp.axis.dpadHorz) {
        gp.axis.dpadHorz.setValue(horizontal);
      }
    };

    return {
      backend: "vigemclient",
      supportsSlot(slot) {
        return !!pads[slot];
      },
      button(slot, btn, press) {
        const gp = pads[slot];
        if (!gp) {
          return;
        }

        const axis = gp.axis;
        const button = gp.button;

        if (btn === "LT") {
          axis.leftTrigger.setValue(press ? 1 : 0);
          gp.update();
          return;
        }
        if (btn === "RT") {
          axis.rightTrigger.setValue(press ? 1 : 0);
          gp.update();
          return;
        }

        if (btn === "UP") {
          dpadState[slot].up = !!press;
          applyDpadState(slot);
          gp.update();
          return;
        }
        if (btn === "DOWN") {
          dpadState[slot].down = !!press;
          applyDpadState(slot);
          gp.update();
          return;
        }
        if (btn === "LEFT") {
          dpadState[slot].left = !!press;
          applyDpadState(slot);
          gp.update();
          return;
        }
        if (btn === "RIGHT") {
          dpadState[slot].right = !!press;
          applyDpadState(slot);
          gp.update();
          return;
        }

        const name = mapVigemButtons[btn];
        if (!name || !button[name]) {
          return;
        }

        button[name].setValue(!!press);
        gp.update();
      },
      axis(slot, lx, ly, rx, ry) {
        const gp = pads[slot];
        if (!gp) {
          return;
        }

        gp.axis.leftX.setValue(clamp(lx, -1, 1));
        gp.axis.leftY.setValue(clamp(ly, -1, 1));
        gp.axis.rightX.setValue(clamp(rx, -1, 1));
        gp.axis.rightY.setValue(clamp(ry, -1, 1));
        gp.update();
      },
      reset(slot) {
        const gp = pads[slot];
        if (!gp) {
          return;
        }

        try {
          dpadState[slot] = { up: false, down: false, left: false, right: false };
          if (gp.axis) {
            if (gp.axis.leftX) gp.axis.leftX.setValue(0);
            if (gp.axis.leftY) gp.axis.leftY.setValue(0);
            if (gp.axis.rightX) gp.axis.rightX.setValue(0);
            if (gp.axis.rightY) gp.axis.rightY.setValue(0);
            if (gp.axis.dpadVert) gp.axis.dpadVert.setValue(0);
            if (gp.axis.dpadHorz) gp.axis.dpadHorz.setValue(0);
            if (gp.axis.leftTrigger) gp.axis.leftTrigger.setValue(0);
            if (gp.axis.rightTrigger) gp.axis.rightTrigger.setValue(0);
          }
          if (gp.button) {
            for (const key of Object.keys(mapVigemButtons)) {
              const btnName = mapVigemButtons[key];
              if (gp.button[btnName]) {
                gp.button[btnName].setValue(false);
              }
            }
          }
        } catch (_) {}

        gp.update();
      },
      disconnectAll() {
        for (const slot of Object.keys(pads)) {
          const gp = pads[slot];
          if (!gp) {
            continue;
          }
          try {
            this.reset(Number(slot));
          } catch (_) {
          }
          try {
            if (typeof gp.disconnect === "function") {
              gp.disconnect();
            }
          } catch (_) {
          }
        }
      }
    };
  } catch (err) {
    console.log("[gamepad] no supported gamepad package loaded");
  }

  return createNoopGamepadOutput();
}

function createNoopGamepadOutput() {
  return {
    backend: "none",
    supportsSlot() {
      return false;
    },
    button() {
    },
    axis() {
    },
    reset() {
    },
    disconnectAll() {
    }
  };
}

function send(ws, payload) {
  if (!ws || ws.readyState !== WebSocket.OPEN) {
    return;
  }
  ws.send(JSON.stringify(payload));
}

function broadcastDashboards(payload) {
  for (const ws of state.dashboards) {
    send(ws, payload);
  }
}

function broadcastLobby() {
  const payload = { type: "lobby_update", players: buildPlayersSnapshot() };
  for (let slot = 1; slot <= MAX_PLAYERS; slot += 1) {
    const ws = state.players[slot].ws;
    if (ws) {
      send(ws, payload);
    }
  }
  broadcastDashboards(payload);
}

function sendStateToDashboard(ws) {
  send(ws, { type: "lobby_update", players: buildPlayersSnapshot() });
  send(ws, {
    type: "pad_status",
    backend: state.gamepadBackend,
    readyCount: state.gamepadReadyCount,
    players: buildPlayersSnapshot()
  });
  send(ws, { type: "input_snapshot", log: state.logs.slice(-MAX_LOG) });
  send(ws, {
    type: "layout_snapshot",
    layouts: {
      1: state.players[1].layout,
      2: state.players[2].layout,
      3: state.players[3].layout,
      4: state.players[4].layout,
      5: state.players[5].layout,
      6: state.players[6].layout
    },
    layoutKeys: LAYOUT_KEYS
  });
  send(ws, { type: "layout_profiles", profiles: getLayoutProfileList() });
}

function broadcastLayoutProfiles() {
  const payload = { type: "layout_profiles", profiles: getLayoutProfileList() };
  for (let slot = 1; slot <= MAX_PLAYERS; slot += 1) {
    const ws = state.players[slot].ws;
    if (ws) {
      send(ws, payload);
    }
  }
  broadcastDashboards(payload);
}

function getLayoutProfileList() {
  const list = [];
  for (const id of Object.keys(state.layoutProfiles)) {
    const profile = state.layoutProfiles[id];
    if (!profile || typeof profile !== "object") {
      continue;
    }
    const name = sanitizeProfileName(profile.name || "") || "Profile";
    const owner = sanitizeName(profile.owner || "Shared");
    list.push({
      id,
      name,
      owner,
      updatedAt: Number(profile.updatedAt) || 0
    });
  }

  list.sort((a, b) => b.updatedAt - a.updatedAt || a.owner.localeCompare(b.owner) || a.name.localeCompare(b.name));
  return list;
}

function buildPlayersSnapshot() {
  const players = [];
  for (let slot = 1; slot <= MAX_PLAYERS; slot += 1) {
    const p = state.players[slot];
    players.push({
      slot: p.slot,
      name: p.name,
      color: p.color,
      mode: p.mode,
      ping: p.ping,
      connected: p.connected,
      inputCount: p.inputCount,
      droppedInputCount: p.droppedInputCount,
      padReady: !!p.padReady,
      padBackend: p.padBackend || "none"
    });
  }
  return players;
}

function initializeGamepadOutput() {
  gamepadOutput = createGamepadOutput();
  synchronizeGamepadStatus();
  console.log(`[gamepad] backend=${state.gamepadBackend} ready=${state.gamepadReadyCount}/${MAX_PLAYERS}`);
  if (state.gamepadReadyCount === 0) {
    console.log("[gamepad] no virtual Xbox controllers are ready; input dispatch will be blocked");
  }
  broadcastLobby();
  broadcastDashboards({
    type: "pad_status",
    backend: state.gamepadBackend,
    readyCount: state.gamepadReadyCount,
    players: buildPlayersSnapshot()
  });
}

function synchronizeGamepadStatus() {
  state.gamepadBackend = String(gamepadOutput.backend || "none");
  let readyCount = 0;
  for (let slot = 1; slot <= MAX_PLAYERS; slot += 1) {
    const ready = !!gamepadOutput.supportsSlot(slot);
    state.players[slot].padReady = ready;
    state.players[slot].padBackend = ready ? state.gamepadBackend : "none";
    if (ready) {
      readyCount += 1;
    }
  }
  state.gamepadReadyCount = readyCount;
}

function toXInputStickValue(value) {
  const normalized = clamp(Number(value) || 0, -1, 1);
  if (normalized <= -1) {
    return -32768;
  }
  if (normalized >= 1) {
    return 32767;
  }
  return Math.round(normalized * 32767);
}

function sanitizeName(name) {
  return String(name || "").trim().slice(0, 24) || "Player";
}

function sanitizeProfileName(name) {
  return String(name || "")
    .trim()
    .replace(/[^a-zA-Z0-9 _-]/g, "")
    .slice(0, 30);
}


function getDefaultLayout() {
  const out = {};
  for (const key of LAYOUT_KEYS) {
    out[key] = { x: 0, y: 0, scale: 1 };
  }
  out.controls = {};
  out.motion = { ...MOTION_DEFAULTS };
  return out;
}

function getLayoutForSlot(slot) {
  return sanitizeLayout(state.layouts[String(slot)]);
}

function sanitizeLayout(rawLayout) {
  const out = getDefaultLayout();
  const input = rawLayout && typeof rawLayout === "object" ? rawLayout : {};

  for (const key of LAYOUT_KEYS) {
    const value = input[key] && typeof input[key] === "object" ? input[key] : {};
    out[key] = {
      x: clamp(Number(value.x) || 0, -240, 240),
      y: clamp(Number(value.y) || 0, -240, 240),
      scale: clamp(Number(value.scale) || 1, 0.55, 1.9)
    };
  }

  const controls = input.controls && typeof input.controls === "object" ? input.controls : {};
  out.controls = {};
  for (const key of LAYOUT_KEYS) {
    const mapped = String(controls[key] || key).toUpperCase();
    if (BUTTONS.includes(mapped)) {
      out.controls[key] = mapped;
    }
  }

  const motion = input.motion && typeof input.motion === "object" ? input.motion : {};
  out.motion = {
    sensitivity: clamp(Number(motion.sensitivity) || MOTION_DEFAULTS.sensitivity, 10, 60),
    deadzone: clamp(Number(motion.deadzone) || MOTION_DEFAULTS.deadzone, 0, 12)
  };

  return out;
}


function loadLayouts() {
  try {
    if (fs.existsSync(LAYOUT_PATH)) {
      const raw = fs.readFileSync(LAYOUT_PATH, "utf8");
      const parsed = JSON.parse(raw);
      if (parsed && typeof parsed === "object") {
        state.layouts = parsed;
      }
    }
  } catch (err) {
    state.layouts = {};
  }
}

function saveLayouts() {
  try {
    fs.writeFileSync(LAYOUT_PATH, JSON.stringify(state.layouts, null, 2), "utf8");
  } catch (err) {
    console.log("[layouts] failed to write layouts.json", err.message);
  }
}

function loadLayoutProfiles() {
  try {
    if (fs.existsSync(LAYOUT_PROFILE_PATH)) {
      const raw = fs.readFileSync(LAYOUT_PROFILE_PATH, "utf8");
      const parsed = JSON.parse(raw);
      if (parsed && typeof parsed === "object") {
        const normalized = {};
        for (const key of Object.keys(parsed)) {
          const value = parsed[key];
          if (value && typeof value === "object" && value.layout) {
            const id = String(value.id || key);
            normalized[id] = {
              id,
              name: sanitizeProfileName(value.name || "") || sanitizeProfileName(key) || "Profile",
              owner: sanitizeName(value.owner || "Shared"),
              layout: sanitizeLayout(value.layout),
              updatedAt: Number(value.updatedAt) || Date.now()
            };
          } else {
            const legacyName = sanitizeProfileName(key) || "Profile";
            const id = `Shared::${legacyName}`;
            normalized[id] = {
              id,
              name: legacyName,
              owner: "Shared",
              layout: sanitizeLayout(value),
              updatedAt: Date.now()
            };
          }
        }
        state.layoutProfiles = normalized;
      }
    }
  } catch (err) {
    state.layoutProfiles = {};
  }
}

function saveLayoutProfiles() {
  try {
    fs.writeFileSync(LAYOUT_PROFILE_PATH, JSON.stringify(state.layoutProfiles, null, 2), "utf8");
  } catch (err) {
    console.log("[layout-profiles] failed to write layout_profiles.json", err.message);
  }
}

function safeJson(raw) {
  try {
    if (Buffer.isBuffer(raw)) {
      return JSON.parse(raw.toString("utf8"));
    }
    if (typeof raw === "string") {
      return JSON.parse(raw);
    }
    return JSON.parse(String(raw));
  } catch (err) {
    return null;
  }
}

function clamp(value, min, max) {
  return Math.max(min, Math.min(max, value));
}

function parseHost(input) {
  return String(input || "")
    .trim()
    .replace(/^https?:\/\//i, "")
    .replace(/\/.*$/, "")
    .replace(/:\d+$/, "");
}

function isRoutableHost(host) {
  const value = parseHost(host).toLowerCase();
  if (!value) {
    return false;
  }
  if (value === "localhost" || value === "0.0.0.0" || value === "::1") {
    return false;
  }
  if (value.startsWith("127.")) {
    return false;
  }
  return true;
}

function buildConnectionInfo(requestHost = "") {
  const localIp = detectLocalIp();
  const preferredHost = isRoutableHost(requestHost) ? parseHost(requestHost) : localIp;
  const hosts = [];

  for (const host of [preferredHost, ...listLanIps()]) {
    if (host && !hosts.includes(host)) {
      hosts.push(host);
    }
  }

  const host = hosts[0] || localIp || "127.0.0.1";
  return {
    host,
    hosts,
    wsUrl: `ws://${host}:${WS_PORT}`,
    controllerUrl: `http://${host}:${HTTP_PORT}/controller?host=${encodeURIComponent(host)}&auto=1`,
    dashboardUrl: `http://${host}:${HTTP_PORT}/dashboard`,
    qrUrl: `http://${host}:${HTTP_PORT}/pair-qr.svg`
  };
}

function detectLocalIp() {
  const ips = listLanIps();
  if (ips.length > 0) {
    return ips[0];
  }
  return "127.0.0.1";
}

function listLanIps() {
  const interfaces = os.networkInterfaces();
  const candidates = [];

  for (const name of Object.keys(interfaces)) {
    for (const item of interfaces[name]) {
      if (item.family === "IPv4" && !item.internal && item.address) {
        candidates.push({ name, address: item.address });
      }
    }
  }

  candidates.sort((a, b) => scoreAdapter(b) - scoreAdapter(a));
  return candidates.map((c) => c.address);
}

function scoreAdapter(candidate) {
  const name = String(candidate.name || "").toLowerCase();
  let score = 0;

  if (/(wi-?fi|wlan|wireless)/i.test(name)) {
    score += 100;
  }
  if (/ethernet/i.test(name)) {
    score += 40;
  }
  if (/(virtualbox|vmware|hyper-v|loopback|tap|tun)/i.test(name)) {
    score -= 100;
  }

  return score;
}
