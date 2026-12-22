Task: implement md-layer-proxy, steps 1 and 2 of the Plan in WL_PROXY_DESIGN.md, in a NEW folder /home/david/Projects/minidesktop/wlproxy (a plain folder in the monorepo). Create nothing outside it.
Follow .agents/wlproxy-common.md. A real Chromium trace is in .agents/wlproxy-chromium-trace.txt. wallpaper/src/wayland.zig shows the house style for wire code (read only).

Build
- Pure Zig, Linux only, no libwayland, single-threaded, poll loop, ReleaseSmall by default. build.zig, build.zig.zon, Makefile (build, test, install, uninstall like the other tools), README.md.
- Usage: `md-layer-proxy [--config FILE] [--log] -- COMMAND ARGS...`. It creates a listening socket wayland-md-N in $XDG_RUNTIME_DIR (0600, with a lock file so a live socket is never stolen), connects upstream to the original $WAYLAND_DISPLAY (absolute paths allowed), and runs COMMAND with WAYLAND_DISPLAY set to the new socket.
- COMMAND must inherit all open descriptors, especially 3 and 4 (aerogel's --remote-debugging-pipe), and the proxy must not keep its own copies of them open, or the other end never sees EOF. The process aerogel spawned must behave like the browser itself: same PID for COMMAND (fork the proxy off, then exec COMMAND in the original process), so signals and exit status work. The proxy exits, and removes its socket, when COMMAND has gone and no client is left. All proxy sockets are CLOEXEC.

Step 1, pass-through
- Correct SCM_RIGHTS forwarding in both directions, in order, handling MSG_CTRUNC as an error; partial reads and writes; bounded queues with back-pressure; several clients at once; close the peer on EOF after flushing.

Step 2, one widget kind
- Keep the translator pure: bytes in, bytes out, no I/O, so it can be unit tested. Implement holding and deciding, ID reuse, request and event translation, decorations, synthetic configures with swallowed acks, and delete_id tracking, all as in the design.
- Popups with a widget parent are part of this step, since a missed one is a fatal protocol error.
- The registry's layer-shell global must have been seen; without it, widgets stay normal windows.
- Verify every opcode, argument order and enum value against the upstream XML (wayland.xml, xdg-shell.xml, xdg-decoration-unstable-v1.xml, wlr-layer-shell-unstable-v1.xml). Get them from the web if they aren't installed. Don't vendor them; cite versions in comments.
- Config: a simple line format, one widget per line: `APP_ID key=value ...` with the keys in the design. APP_ID may end in `*`. No control socket yet.
- Parse defensively: sizes under 8, not a multiple of 4, or strings overrunning the message close that connection and never crash the proxy.

Tests
- `zig build test`: replay a recorded Chromium window creation as binary fixtures (add a hidden --record option), split at every byte offset, giving identical output; normal window passes through byte-identical; widget conversion checked message by message; popup parent rewrite; decoration object; hold released by sync and by timeout; ID reuse after delete_id; descriptor order; malformed input.
- Live, in a nested niri if you can (`niri -c <own temp config>` run from this session opens as a window; give it its own WAYLAND_DISPLAY and NIRI_SOCKET and don't let it import environment into the session). Use a small driver script with a local HTTP page, PWA.install, PWA.changeAppUserSettings displayMode=standalone, and PWA.launch over the debugging pipe. Show that `niri msg layers` lists the widget, that it is absent from `niri msg windows`, that it survives a workspace switch, and that an ordinary window in the same browser still works. Record whether the shadow margin is gone (the set_window_geometry values).
- Report binary size, and RSS from /proc/PID/smaps_rollup.

Stop after step 2 and report. Don't start the control socket.
