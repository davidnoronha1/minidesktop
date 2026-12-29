// Connects to aerogel daemon's local hub (`--hub`, which md-bar and md-launch start it with) and
// keeps the `tabs` channel synced with open Chromium tabs.
// Matches `hub.default_port` in aerogel/src-zig/daemon/hub.zig.
const PORT = 47311;
const HUB_URL = `ws://127.0.0.1:${PORT}/_hub/tabs`;
const DEBOUNCE_MS = 60;
const KEEPALIVE_ALARM = "md-tabs-reconnect";

const MAX_FAVICON_BYTES = 8 * 1024;

let ws = null;
let pushTimer = null;
let retryTimer = null;
let retryMs = 1000;
const faviconCache = new Map(); // origin -> data URL

function originOf(url) {
  if (!url) return "";
  try {
    const u = new URL(url);
    if (u.protocol === "http:" || u.protocol === "https:") return u.origin;
  } catch {}
  return "";
}

function bytesToBase64(bytes) {
  let bin = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    bin += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(bin);
}

async function fetchFavicon(pageUrl) {
  try {
    const favUrl = chrome.runtime.getURL(`/_favicon/?pageUrl=${encodeURIComponent(pageUrl)}&size=32`);
    const res = await fetch(favUrl);
    if (!res.ok) return "";
    const mime = res.headers.get("content-type") || "image/png";
    if (!mime.startsWith("image/")) return "";
    const buf = new Uint8Array(await res.arrayBuffer());
    if (buf.length === 0 || buf.length > MAX_FAVICON_BYTES) return "";
    return `data:${mime};base64,${bytesToBase64(buf)}`;
  } catch {
    return "";
  }
}

// Chromium answers with a globe for a page whose icon it doesn't have, or doesn't have yet.
const placeholder = fetchFavicon("http://no-icon.invalid/");

async function getFavicon(pageUrl, origin) {
  if (!origin) return "";
  if (faviconCache.has(origin)) return faviconCache.get(origin);
  const icon = await fetchFavicon(pageUrl);
  if (!icon || icon === await placeholder) return "";
  faviconCache.set(origin, icon);
  return icon;
}

async function collectPayload() {
  const rawTabs = await chrome.tabs.query({});
  const favicons = {};
  const tabs = [];
  for (const t of rawTabs) {
    const title = t.title || "";
    const url = t.url || "";
    if (!title && !url) continue;
    const origin = originOf(url);
    let favIconUrl = t.favIconUrl && t.favIconUrl.startsWith("data:image/") ? t.favIconUrl : "";
    if (!favIconUrl && origin) {
      const cached = await getFavicon(url, origin);
      if (cached) favicons[origin] = cached;
    }
    tabs.push({
      id: t.id,
      windowId: t.windowId,
      title,
      url,
      favIconUrl,
      active: Boolean(t.active),
      pinned: Boolean(t.pinned),
      lastAccessed: typeof t.lastAccessed === "number" ? t.lastAccessed : 0,
    });
  }
  return { tabs, favicons };
}

async function pushTabs() {
  if (!ws || ws.readyState !== WebSocket.OPEN) return;
  try {
    const payload = await collectPayload();
    ws.send(JSON.stringify(payload));
  } catch (err) {
    console.warn("md-launch tabs push failed:", err);
  }
}

function schedulePush() {
  clearTimeout(pushTimer);
  pushTimer = setTimeout(() => {
    pushTimer = null;
    void pushTabs();
  }, DEBOUNCE_MS);
}

async function handleCommand(raw) {
  let msg;
  try {
    msg = JSON.parse(raw);
  } catch {
    return;
  }
  if (!msg || typeof msg !== "object") return;
  try {
    if (msg.action === "focus" && typeof msg.tabId === "number") {
      await chrome.tabs.update(msg.tabId, { active: true });
      if (typeof msg.windowId === "number") {
        await chrome.windows.update(msg.windowId, { focused: true });
      }
    } else if (msg.action === "close" && typeof msg.tabId === "number") {
      await chrome.tabs.remove(msg.tabId);
    } else if (msg.action === "refresh") {
      await pushTabs();
    }
  } catch (err) {
    console.warn("md-launch tabs command failed:", msg, err);
  }
}

function scheduleReconnect() {
  if (retryTimer) return;
  const delay = retryMs;
  retryMs = Math.min(retryMs * 2, 10000);
  retryTimer = setTimeout(() => {
    retryTimer = null;
    connect();
  }, delay);
}

function connect() {
  if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;
  let socket;
  try {
    socket = new WebSocket(HUB_URL);
  } catch {
    scheduleReconnect();
    return;
  }
  ws = socket;
  socket.addEventListener("open", () => {
    retryMs = 1000;
    void pushTabs();
  });
  socket.addEventListener("message", (ev) => {
    if (typeof ev.data === "string") void handleCommand(ev.data);
  });
  socket.addEventListener("close", () => {
    if (ws === socket) ws = null;
    scheduleReconnect();
  });
  socket.addEventListener("error", () => {
    try {
      socket.close();
    } catch {}
  });
}

chrome.tabs.onCreated.addListener(schedulePush);
chrome.tabs.onUpdated.addListener((_tabId, info) => {
  if (info.title !== undefined || info.url !== undefined || info.favIconUrl !== undefined || info.status === "complete" || info.pinned !== undefined) {
    schedulePush();
  }
  // Chromium can say so before its favicon store, which getFavicon reads, has the icon.
  if (info.favIconUrl) setTimeout(schedulePush, 2000);
});
chrome.tabs.onRemoved.addListener(schedulePush);
chrome.tabs.onActivated.addListener(schedulePush);
chrome.tabs.onMoved.addListener(schedulePush);
chrome.tabs.onAttached.addListener(schedulePush);
chrome.tabs.onDetached.addListener(schedulePush);
chrome.windows.onFocusChanged.addListener(schedulePush);

chrome.alarms.create(KEEPALIVE_ALARM, { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === KEEPALIVE_ALARM) connect();
});
chrome.runtime.onInstalled.addListener(connect);
chrome.runtime.onStartup.addListener(connect);

connect();
