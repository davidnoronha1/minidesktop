Follow-up on the aerogel daemon fixes you just made in /home/david/Projects/aerogel-daemon (branch daemon-mode). Same rules: only that worktree, no sudo, don't commit (I'll commit after verifying), never push.

## Regression found in live testing (cold start)
`./zig-out/bin/aerogel launch --config demos/bridge_demo/aerogel.cfg.json --socket <tmp sock>` with no daemon running:
- The client autostarts `aerogel-prod daemon`. The daemon loads the app, starts Chromium and opens the window. The daemon log even shows the page loading and "Bridge client authenticated successfully".
- But the client gets `Daemon rejected launch: [window_open_failed] Timeout`, then **falls back to standalone**: it starts its own HTTP server on :6789 and a **second Chromium** (`--app=http://localhost:6789/`) and blocks until that window closes. Result: two windows, two browsers, and a launcher that never returns.
- Before your thread/event-loop changes, the same cold launch took 471 ms (warm 112 ms, reuse 24 ms). The daemon now has only 2 threads (poll loop + native worker), so my guess is that window opening blocks waiting for something (CDP reply / target attach / bridge connect) that only the same event loop can deliver, until the timeout fires. Confirm the real cause before fixing.

## Fix
1. Window opening must never block the event loop: make it a state machine/continuation driven by CDP events and responses, and reply to the launch request when the window is ready (or with a real error).
2. Client fallback policy: fall back to standalone ONLY if the daemon can't be reached or started. If the daemon accepted the request (whatever error it returns afterwards), never start a standalone copy; print the error and exit non-zero. Also make the client's wait timeout cover a cold Chromium start comfortably.
3. Add a regression test for the cold path (spawn the daemon, launch, assert exactly one Chromium process tree and one window, launcher exits 0 quickly), plus a unit test for the fallback decision.
4. While you're in there, investigate (don't necessarily fix) per-app window identity on Wayland: windows opened via Target.createTarget in the shared Chromium all report app_id `chrome-localhost__-Default` or similar, so niri can't float/size one app's windows (e.g. md-dialog) differently. Check what PWA.launch windows report and whether `Browser.setWindowBounds` / createTarget width/height work for sizing. Write findings in docs/daemon.md.

## Verify and report (actual output)
`zig build`, `zig build test`, then live with /usr/bin/chromium (your own --socket, shut down everything you start, and kill any stray standalone processes): cold / warm / new instance key / reuse launch times, daemon threads and RSS (/proc smaps_rollup) with 1 and 3 windows, confirmed single Chromium tree. Before (pre-regression): 471 / 112 / 135 / 24 ms. Concise report.
