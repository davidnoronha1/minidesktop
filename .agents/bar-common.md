# md-bar: shared contract (read fully)

Project: /home/david/Projects/minidesktop (monorepo). New tool folder `bar/`: md-bar, a replacement for the
user's waybar, **replicating it exactly** (no new features). Source of truth for look and behaviour:
~/.config/waybar/config.jsonc and style.css (read them; never edit anything under ~/.config).
The bar is a Chromium `--app` window that `wlproxy/` (md-layer-proxy) turns into a layer-shell panel:
read wlproxy/README.md and WL_PROXY_DESIGN.md. Host = Zig 0.17.1 program using the aerogel library
(`../aerogel`), modelled on dialog/src/web_frontend.zig. UI = Preact/htm from `ui/` (no build step).

## Rules
- Only edit the files assigned to you; other agents are working in bar/ at the same time.
- No git commit/push/stash/checkout/reset. Do not edit aerogel/ or wlproxy/.
- NEVER stop, restart or kill the user's waybar, niri, Chromium or any process you did not start, and never
  change the user's audio volume, brightness, power state or windows. Test GUI things only in a nested niri
  (see wlproxy/tests/_harness.py) with a temporary HOME/XDG_DATA_HOME.
- Keep code small and plain. Report honestly what you verified and what you did not.

## Files
- bar/src/ui/{bar.html,bar.js,bar.css}                       UI agent
- bar/src/tray.zig                                           tray agent
- bar/build.zig, build.zig.zon, Makefile, README.md, src/*.zig (except tray.zig)   host agent

## Transport
- bar.html has `<head>`; the host injects `<meta name="md-bar-token" content="...">` and aerogel's shim
  (`server.injectShim`). Assets are served at /bar.js, /bar.css, /ui/index.js, /ui/ui.css,
  /ui/vendor/{preact,hooks,htm}.mjs (import "./ui/index.js").
- `GET /_md/state` with header `X-MD-Token` returns the state JSON.
- Changes are pushed as the FULL state JSON string: host calls `app.bridge.enqueueMessage("md-bar", json)`,
  page calls `window.aerogel?.onMessage?.("md-bar", cb)` (see dialog/src/ui/dialog.js for payload handling).
- `POST /_md/action` with header `X-MD-Token`, body `{"action": "...", "id": ..., "delta": ...}`.

## State JSON
{
 "workspaces":[{"id":1,"idx":1,"name":null,"output":"eDP-1","active":true,"focused":true}],
 "windows":[{"id":7,"title":"..","app_id":"foot","icon":"data:..."|null,"focused":false,"workspace_id":1}],
 "audio":{"volume":45,"muted":false,"headphone":false} | null,
 "backlight":{"percent":60} | null,
 "tray":[{"id":"..","title":"..","tooltip":"..","icon":"data:..."|null,"status":"Active"|"Passive"|"NeedsAttention","menuOnly":false}]
}
Clock and battery are NOT in the state: the page uses Date and `navigator.getBattery()`.
CSP must allow `img-src 'self' data:`.

## Actions
launcher (fuzzel) | overview (niri msg action toggle-overview) | power (wlogout -b 5) | mixer (pavucontrol)
workspace {id} | window-activate {id} | window-close {id} | window-maximize {id}
volume-mute | volume-step {delta:±1} (5% per step) | brightness-step {delta:±1} (5% per step)
tray-activate {id} | tray-secondary {id} | tray-menu {id} | tray-scroll {id,delta}

## tray.zig API (Linux-only; used by host)
pub const Tray = struct { ... };
pub fn create(allocator: std.mem.Allocator, io: std.Io, on_change: *const fn (ctx: ?*anyopaque) void, ctx: ?*anyopaque) !*Tray;
    // starts its own thread; never blocks the caller; on_change is called from that thread
pub fn writeJson(self: *Tray, s: *std.json.Stringify) !void;   // writes the "tray" ARRAY value; thread-safe
pub const Kind = enum { activate, secondary, menu, scroll };
pub fn action(self: *Tray, kind: Kind, id: []const u8, delta: i32) void;   // thread-safe, non-blocking
pub fn destroy(self: *Tray) void;

## UPDATE (supersedes anything above): event-driven, patches, signals
- No polling anywhere. Host sources: niri event-stream; `pactl subscribe` for audio; kernel uevents for
  backlight (netlink, or `udevadm monitor --udev --subsystem-match=backlight`); D-Bus signals for tray.
  Page: navigator.getBattery() events; clock = one setTimeout to the next minute boundary.
- A pushed message holds ONLY the top-level state keys that changed, e.g. {"audio":{...}}. A null value means
  "hide the module". GET /_md/state still returns everything (fetch it on load, after subscribing).
- Page: one signal per key from "./ui/signals.js" (already vendored; host also serves /ui/signals.js,
  /ui/vendor/signals.mjs, /ui/vendor/signals-core.mjs). A message assigns the signals for its keys inside
  batch(). Each module component reads only its own signal, so only it re-renders.
