#!/opt/homebrew/bin/node
// Playwright launcher: keeps one client connection to the (store) Playwright
// Extension in Tomer's Chrome and uses it to open each MCP session's connect page
// as a BACKGROUND tab from inside Chrome. On macOS any external "open URL" request
// (spawning Chrome, `open -g`, AppleScript) brings Chrome to the front; opening the
// tab from inside Chrome does not.
//
// - Connects itself once per Chrome run (opening its own connect page with
//   `open -g`; that's the only time Chrome may come forward, normally right when
//   Chrome starts).
// - Unix socket ~/.local/state/playwright-launcher/launcher.sock: each patched MCP
//   server sends one JSON line {url}; reply {success, error}.
// Run by launchd (com.tomer.playwright-launcher).
"use strict";
const fs = require("fs");
const net = require("net");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const { execFileSync, spawn } = require("child_process");
const { WebSocketServer } = require("ws");

const EXT_ID = "mmlmfjhmonkocbjadbfplnigmagldckm";
const PROTOCOL_VERSION = 2;
const DIR = path.join(os.homedir(), ".local/state/playwright-launcher");
const SOCK = path.join(DIR, "launcher.sock");
const LOG = path.join(DIR, "launcher.log");
fs.mkdirSync(DIR, { recursive: true, mode: 0o700 });
const log = (...a) => { try { fs.appendFileSync(LOG, `${new Date().toISOString()} ${a.join(" ")}\n`); } catch {} };

function token() {
  const cfg = JSON.parse(fs.readFileSync(path.join(os.homedir(), ".claude.json"), "utf8"));
  return cfg.mcpServers?.playwright?.env?.PLAYWRIGHT_MCP_EXTENSION_TOKEN;
}
function chromeRunning() {
  try { execFileSync("/usr/bin/pgrep", ["-x", "Google Chrome"], { stdio: "ignore" }); return true; } catch { return false; }
}

// ---------------- extension connection ----------------
let ext = null;            // { ws, nextId, pending: Map }
let connecting = false;
let waiters = [];          // resolve fns waiting for ext
const uuid = crypto.randomUUID();
const wss = new WebSocketServer({ host: "127.0.0.1", port: 0, path: `/extension/${uuid}` });
let relayUrl;
wss.on("listening", () => { relayUrl = `ws://127.0.0.1:${wss.address().port}/extension/${uuid}`; log("relay listening", wss.address().port); tick(); });
wss.on("connection", (ws) => {
  if (ext) { ws.close(1000, "launcher already connected"); return; }
  const conn = { ws, nextId: 1, pending: new Map(), initialized: false };
  ws.on("message", (data) => {
    let m; try { m = JSON.parse(data.toString()); } catch { return; }
    if (m.id !== undefined) {
      const p = conn.pending.get(m.id); conn.pending.delete(m.id);
      if (p) m.error ? p.reject(new Error(m.error)) : p.resolve(m.result);
      return;
    }
    if (m.method === "extension.initialized") {
      ext = conn; connecting = false;
      log("extension connected");
      waiters.splice(0).forEach((w) => w());
    } else if (m.method === "chrome.tabs.onCreated" && !conn.cleaned) {
      // Our own initial tab (the reused connect page): close it, we need no tabs.
      conn.cleaned = true;
      const tab = m.params?.[0];
      if (tab?.id !== undefined) setTimeout(() => send(conn, "chrome.tabs.remove", [tab.id]).catch(() => {}), 500);
    }
  });
  ws.on("close", () => {
    log("extension connection closed");
    if (ext === conn) ext = null;
    connecting = false;
    conn.pending.forEach((p) => p.reject(new Error("extension disconnected")));
  });
});
function send(conn, method, params) {
  return new Promise((resolve, reject) => {
    const id = conn.nextId++;
    conn.pending.set(id, { resolve, reject });
    conn.ws.send(JSON.stringify({ id, method, params }));
    setTimeout(() => { if (conn.pending.delete(id)) reject(new Error(`${method} timeout`)); }, 15000);
  });
}
function connectUrl(relay, opts = {}) {
  const u = new URL(`chrome-extension://${EXT_ID}/connect.html`);
  u.searchParams.set("mcpRelayUrl", relay);
  u.searchParams.set("client", JSON.stringify({ name: "playwright-launcher" }));
  u.searchParams.set("protocolVersion", String(PROTOCOL_VERSION));
  u.searchParams.set("tabGroup", "false");
  u.searchParams.set("background", "true");
  u.searchParams.set("token", token());
  return u.toString();
}
// Opening our own connect page is the one external "open URL" left, and it can
// bring Chrome forward. Only do it when that can't interrupt Tomer: Chrome is
// already frontmost, he's been idle 2+ minutes, or the screen is locked.
// A session that needs the browser right now overrides this (force).
function quietMoment() {
  try {
    const io = execFileSync("/usr/sbin/ioreg", ["-c", "IOHIDSystem"], { encoding: "utf8" });
    const idle = Number((io.match(/"HIDIdleTime" = (\d+)/) || [])[1] || 0) / 1e9;
    if (idle > 120) return true;
    const root = execFileSync("/usr/sbin/ioreg", ["-n", "Root", "-d1"], { encoding: "utf8" });
    if (/"CGSSessionScreenIsLocked"=Yes/.test(root)) return true;
    const front = execFileSync("/usr/bin/osascript", ["-e", 'tell application "System Events" to get name of first process whose frontmost is true'], { encoding: "utf8" }).trim();
    return front === "Google Chrome";
  } catch { return false; }
}
function connectSelf(force = false) {
  if (ext || connecting || !relayUrl || !chromeRunning()) return;
  if (!force && !quietMoment()) return;
  connecting = true;
  log("opening own connect page");
  spawn("/usr/bin/open", ["-g", "-a", "Google Chrome", connectUrl(relayUrl)], { detached: true, stdio: "ignore" }).unref();
  setTimeout(() => { if (!ext) connecting = false; }, 20000);   // allow a retry
}
function tick() { connectSelf(); }
setInterval(tick, 3000);
function waitForExt(ms) {
  if (ext) return Promise.resolve();
  return new Promise((resolve, reject) => {
    const t = setTimeout(() => { waiters = waiters.filter((w) => w !== done); reject(new Error("extension not connected (is Chrome running?)")); }, ms);
    const done = () => { clearTimeout(t); resolve(); };
    waiters.push(done);
    if (!chromeRunning()) spawn("/usr/bin/open", ["-g", "-a", "Google Chrome"], { detached: true, stdio: "ignore" }).unref();
    connectSelf(true);
    const retry = setInterval(() => { if (ext) clearInterval(retry); else connectSelf(true); }, 2000);
    setTimeout(() => clearInterval(retry), ms);
  });
}

// ---------------- socket for MCP servers ----------------
try { fs.unlinkSync(SOCK); } catch {}
const server = net.createServer((sock) => {
  let buf = "";
  const reply = (o) => { if (!sock.destroyed) sock.end(JSON.stringify(o) + "\n"); };
  sock.on("data", async (d) => {
    buf += d;
    const nl = buf.indexOf("\n");
    if (nl < 0) return;
    let req;
    try { req = JSON.parse(buf.slice(0, nl)); } catch { return reply({ success: false, error: "bad request" }); }
    if (typeof req.url !== "string" || !req.url.startsWith(`chrome-extension://${EXT_ID}/connect.html?`))
      return reply({ success: false, error: "url must be the Playwright Extension connect page" });
    try {
      await waitForExt(25000);
      await send(ext, "chrome.tabs.create", [{ url: req.url, active: false }]);
      log("opened session connect page");
      reply({ success: true });
    } catch (e) {
      log("open failed:", e.message);
      reply({ success: false, error: e.message });
    }
  });
  sock.on("error", () => {});
});
server.listen(SOCK, () => { fs.chmodSync(SOCK, 0o600); log("socket listening", SOCK, "pid", process.pid); });
process.on("SIGTERM", () => { try { fs.unlinkSync(SOCK); } catch {} process.exit(0); });
