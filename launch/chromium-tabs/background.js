// Connects to aerogel daemon's local hub (`--hub`, which md-bar and md-launch start it with) and
// keeps two channels synced: `tabs` with the open tabs, for md-launch, and `tab-audio` with those
// that have sound, for md-bar.
// Matches `hub.default_port` in aerogel/src-zig/daemon/hub.zig.
const PORT = 47311;
const DEBOUNCE_MS = 60;
const KEEPALIVE_ALARM = "md-tabs-reconnect";

const MAX_FAVICON_BYTES = 8 * 1024;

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

// Tabs whose volume isn't 100%, by id. Kept by Chromium, since it stops this worker now and then.
const volumes = chrome.storage.session.get("volumes").then((stored) => new Map(stored.volumes));
/** Tabs with sound that has no media element to turn down. They can only be muted. */
const fixedVolume = new Set();

async function saveVolume(tabId, percent) {
  const map = await volumes;
  if (percent === 100) map.delete(tabId);
  else map.set(tabId, percent);
  await chrome.storage.session.set({ volumes: [...map] });
}

/**
 * Runs in the page. Multiplies the volume of its audio and video by `factor`, and returns whether
 * there are any. The page keeps seeing the volume it set itself, so it won't save ours as its own.
 */
async function scaleVolume(factor) {
  const key = Symbol.for("md-tab-volume");
  let scale = window[key];
  if (!scale) {
    const proto = HTMLMediaElement.prototype;
    const volume = Object.getOwnPropertyDescriptor(proto, "volume");
    const time = Object.getOwnPropertyDescriptor(proto, "currentTime");
    const play = proto.play;
    const own = new WeakMap(); // element -> the volume the page gave it
    const known = new Set(); // WeakRefs, as elements needn't be in the document
    const add = (element) => {
      if (own.has(element)) return;
      own.set(element, volume.get.call(element));
      known.add(new WeakRef(element));
      volume.set.call(element, own.get(element) * scale.factor);
    };
    scale = {
      factor: 1,
      set(value) {
        scale.factor = value;
        document.querySelectorAll("audio, video").forEach(add);
        for (const ref of known) {
          const element = ref.deref();
          if (element) volume.set.call(element, own.get(element) * value);
          else known.delete(ref);
        }
      },
      any: () => known.size > 0,
    };
    Object.defineProperty(window, key, { value: scale });
    Object.defineProperty(proto, "volume", {
      ...volume,
      get() {
        return own.has(this) ? own.get(this) : volume.get.call(this);
      },
      set(value) {
        volume.set.call(this, value); // throws for a value out of range
        own.set(this, volume.get.call(this));
        known.add(new WeakRef(this));
        volume.set.call(this, own.get(this) * scale.factor);
      },
    });
    // Players ask for the time as they play, which finds elements outside the document.
    Object.defineProperty(proto, "currentTime", {
      ...time,
      get() {
        const now = time.get.call(this);
        add(this);
        return now;
      },
    });
    proto.play = function () {
      add(this);
      return play.call(this);
    };
    document.addEventListener("play", (event) => event.target instanceof HTMLMediaElement && add(event.target), true);
  }
  scale.set(factor);
  if (!scale.any()) await new Promise((done) => setTimeout(done, 500));
  return scale.any();
}

/** Whether the tab has anything to turn down. */
async function applyVolume(tabId, percent) {
  try {
    const frames = await chrome.scripting.executeScript({
      target: { tabId, allFrames: true },
      world: "MAIN",
      injectImmediately: true,
      func: scaleVolume,
      args: [percent / 100],
    });
    return frames.some((frame) => frame.result);
  } catch {
    return false; // Chromium's own pages don't let extensions in.
  }
}

async function setVolume(tabId, percent) {
  await saveVolume(tabId, percent);
  tabAudio.schedulePush();
  if (await applyVolume(tabId, percent)) {
    fixedVolume.delete(tabId);
  } else {
    fixedVolume.add(tabId);
    await saveVolume(tabId, 100);
  }
  tabAudio.schedulePush();
}

/** Tabs playing sound, and those muted or turned down, which may not count as playing. */
async function collectAudio() {
  const map = await volumes;
  const tabs = (await chrome.tabs.query({})).filter((t) => t.audible || t.mutedInfo?.muted || map.has(t.id));
  return Promise.all(tabs.map(async (t) => ({
    id: t.id,
    title: t.title || t.url || "",
    icon: t.favIconUrl?.startsWith("data:image/") ? t.favIconUrl : await getFavicon(t.url, originOf(t.url)),
    muted: Boolean(t.mutedInfo?.muted),
    volume: map.get(t.id) ?? 100,
    adjustable: !fixedVolume.has(t.id),
  })));
}

async function handleTabs(msg) {
  if (msg.action === "focus" && typeof msg.tabId === "number") {
    await chrome.tabs.update(msg.tabId, { active: true });
    if (typeof msg.windowId === "number") {
      await chrome.windows.update(msg.windowId, { focused: true });
    }
  } else if (msg.action === "close" && typeof msg.tabId === "number") {
    await chrome.tabs.remove(msg.tabId);
  } else if (msg.action === "refresh") {
    await tabList.push();
  }
}

async function handleAudio(msg) {
  if (typeof msg.tabId !== "number") return;
  if (msg.action === "mute") {
    await chrome.tabs.update(msg.tabId, { muted: Boolean(msg.muted) });
  } else if (msg.action === "volume" && Number.isFinite(msg.percent)) {
    await setVolume(msg.tabId, Math.min(100, Math.max(0, msg.percent)));
  }
}

/** A channel of the hub: sends it what `collect` returns, and gives `handle` the commands from it. */
function openChannel(name, collect, handle) {
  let ws = null;
  let pushTimer = null;
  let retryTimer = null;
  let retryMs = 1000;

  async function push() {
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    try {
      const payload = JSON.stringify(await collect());
      ws?.send(payload);
    } catch (err) {
      console.warn(`${name} push failed:`, err);
    }
  }

  function schedulePush() {
    clearTimeout(pushTimer);
    pushTimer = setTimeout(push, DEBOUNCE_MS);
  }

  async function receive(raw) {
    try {
      const msg = JSON.parse(raw);
      if (msg && typeof msg === "object") await handle(msg);
    } catch (err) {
      console.warn(`${name} command failed:`, raw, err);
    }
  }

  function scheduleReconnect() {
    if (retryTimer) return;
    retryTimer = setTimeout(() => {
      retryTimer = null;
      connect();
    }, retryMs);
    retryMs = Math.min(retryMs * 2, 10000);
  }

  function connect() {
    if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;
    const socket = new WebSocket(`ws://127.0.0.1:${PORT}/_hub/${name}`);
    ws = socket;
    socket.addEventListener("open", () => {
      retryMs = 1000;
      void push();
    });
    socket.addEventListener("message", (ev) => {
      if (typeof ev.data === "string") void receive(ev.data);
    });
    socket.addEventListener("close", () => {
      if (ws === socket) ws = null;
      scheduleReconnect();
    });
    socket.addEventListener("error", () => socket.close());
  }

  return { connect, push, schedulePush };
}

const tabList = openChannel("tabs", collectPayload, handleTabs);
const tabAudio = openChannel("tab-audio", collectAudio, handleAudio);

function connect() {
  tabList.connect();
  tabAudio.connect();
}

const { schedulePush } = tabList;
chrome.tabs.onCreated.addListener(schedulePush);
chrome.tabs.onUpdated.addListener((_tabId, info) => {
  if (info.title !== undefined || info.url !== undefined || info.favIconUrl !== undefined || info.status === "complete" || info.pinned !== undefined) {
    schedulePush();
  }
  // Chromium can say so before its favicon store, which getFavicon reads, has the icon.
  if (info.favIconUrl) setTimeout(schedulePush, 2000);
});
chrome.tabs.onUpdated.addListener(async (tabId, info) => {
  if (info.audible !== undefined || info.mutedInfo || info.title !== undefined || info.favIconUrl) tabAudio.schedulePush();
  if (info.status === "loading") fixedVolume.delete(tabId);
  // Another page, or a new frame, starts at full volume.
  if (info.status || info.audible) {
    const percent = (await volumes).get(tabId);
    if (percent !== undefined) await applyVolume(tabId, percent);
  }
});
chrome.tabs.onRemoved.addListener(async (tabId) => {
  schedulePush();
  fixedVolume.delete(tabId);
  if ((await volumes).has(tabId)) await saveVolume(tabId, 100);
  tabAudio.schedulePush();
});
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
