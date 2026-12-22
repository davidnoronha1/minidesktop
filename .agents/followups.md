# Four follow-ups: do them in this order, one commit (or a few) each

Repos: aerogel = /home/david/Projects/aerogel (branch file-capability);
minidesktop = /home/david/Projects/minidesktop (branch master). minidesktop/aerogel is a
submodule checkout of aerogel; its `local` remote is /home/david/Projects/aerogel.
Read aerogel's CLAUDE.md, docs/daemon.md, docs/files.md, docs/platform.md first.
Zig 0.17.1 is at ~/.local/bin/zig; Chromium at /usr/bin/chromium.

## Rules
- ALL OS-specific code in aerogel goes in src-zig/platform/ only. x86_64-macos,
  aarch64-macos, x86_64-windows and x86_64-freebsd must still compile.
- Commit verified work yourself with the global git identity (do not set per-repo identity),
  no co-author trailers. DO NOT PUSH.
- No sudo, no package installs, no `xdg-mime default`, no `make install` into the real $HOME.
- Kill only processes you started. Live tests use their own daemon socket / profile dirs,
  never the user's daemon; prefer headless Chromium so no windows pop up.
- Keep the daemon small: a few threads, a few MB. No thread per connection, no pool.
- Do not delete individual files from .zig-cache (remove the whole directory if needed).

## 1. Standalone aerogel must exit when its Chromium exits (older bug)
It logs "shutting down" but the process stays alive. Find the real cause (what is still
blocking), fix it, add a test that fails without the fix, and verify live with md-pdf or the
demo: close/kill the browser you started, the aerogel process exits with no leftovers.

## 2. HTTP connection reuse in the daemon (aerogel)
Keep-alive for HTTP/1.1 requests in src-zig/daemon/http_conn.zig. Reuse only when the request
body was fully consumed and framing is unambiguous; honour `Connection: close`; HTTP/1.0 closes;
close after errors. Handle bytes already buffered after the previous request. Host routing,
Origin checks and grant checks apply to EVERY request. Add an idle timeout between requests,
and make sure idle kept-alive connections cannot exhaust the 256 cap (evict the oldest idle one)
or delay daemon shutdown / app unload. Test with real Chromium that connections are reused.

## 3. Upload chunk writes and first-time gzip off the loop thread (aerogel)
Both must no longer block the poll loop. Reuse the existing on-demand worker thread
(save_worker.zig, rename if it now does more) rather than adding threads. Upload writes need
backpressure (bounded memory, stop reading the socket while a chunk is in flight) and keep
order; disconnect/timeout mid-write must not use-after-free or leave temp files. A long save
should not needlessly delay the short jobs queued behind it; if it can, say so in your report.
The same file requested twice during its first gzip must be safe. Standalone mode keeps working.

## 4. md-pdf runs through the shared daemon (minidesktop/pdf, plus aerogel if needed)
`md-pdf file.pdf` should use aerogel.client.launch with an explicit read_write file grant
(LaunchOptions.files) and an instance key per canonical file, and the page should take the
file from launchArgs.files (and onLaunch) instead of /_mdpdf/init, which cannot exist in
the daemon. Requirements:
- Keep: open, annotate, Ctrl+S in place, conflict detection, Save As, the open screen and
  path opening when started with no file, unsaved-changes warning, large-file streaming.
- Standalone fallback (AEROGEL_NO_DAEMON=1 / daemon unavailable) still works.
- The build must produce/install the daemon binary where the launcher finds it, without the
  user installing aerogel separately (see client.zig for how it is located). `make install`
  / `uninstall` cover it (test with a temporary HOME/PREFIX only).
- Do not silently widen file access. Today: with a file, the native sandbox is that file's
  directory; with none, $HOME and /tmp (a known over-grant). The daemon's sandbox comes from
  the static app config, shared by all windows. Pick the narrowest design that keeps the
  features, and state the access difference plainly in your report and the pdf README.
- Update pdf/scripts/e2e_test.py to test the daemon path (and keep a standalone check), and
  report cold and warm launch times measured both ways.
- Commit aerogel changes first; then in minidesktop update the submodule to that commit
  (fetch from the `local` remote) and commit it with the pdf changes.

## Verify and report
From clean caches: aerogel `zig build test`, the 4 cross-compiles, the grep for OS calls
outside src-zig/platform/; pdf, dialog, wallpaper build and tests against the new aerogel;
live checks for 1-4 including daemon thread count and memory. Update docs, and append a short
status section to minidesktop/.agents/RESUME.md. Report what you did NOT verify.

## Added by the user (same rules, separate commits)

## 5. exportLibrary builds the FnDef itself (aerogel, Zig)
Callers must not need aerogel.fnDef(). A function value has no name in Zig, so take names
from fields: `aerogel.exportLibrary(.{ .functions = .{ .hello = hello } })`. Keep a clear
compile error for wrong shapes/signatures. Update every caller (bridge_demo, pdf, wallpaper,
any other), docs and comments. Keeping the old fnDef tuple working too is fine.

## 6. Optional built-in filesystem capability in aerogel
User: md-pdf's native library only does very basic fs work; aerogel should offer that as an
optional built-in native capability, so such apps need no native library.
- Off by default. An app opts in in its config, and only the functions it allows are callable
  (same permissions.functions / strictOrigin rules as native functions). No new access for
  apps that do not opt in.
- Confined to the app's configured read/write roots, both standalone and daemon. In the daemon
  run it on the app's sandboxed worker (Landlock), and ALSO check paths in the host (resolved
  path, symlinks, `..`), since other platforms have no Landlock. OS calls in platform/ only.
- Cover what md-pdf needs (open -> file grant token, stat, create/Save As with conflict and
  overwrite protection, revoke) plus directory listing. Bytes keep streaming through the file
  grant endpoint, not the bridge. No delete/rename unless something needs it.
- Then md-pdf drops native/ entirely and uses it (move its tests into aerogel). Do not change
  wallpaper's native module; just report whether the built-in could replace it.
- Document it (docs/files.md or a new doc).
If you have not finished item 4 yet, do 5 and 6 first where that avoids porting md-pdf twice.

## 7. One browser profile, and stable origins (user asked to verify)
No new aerogel app or launch may create a new browser profile (profiles are hundreds of files).
Code reading says: standalone shares ~/.local/share/aerogel/browser, the daemon shares
.../daemon-browser. Verify it live with a temporary XDG_DATA_HOME (two different apps, several
launches, standalone and daemon; also the PWA pre-install path and Firefox path by reading) and
add a test that guards it. Fix anything that makes a per-app or per-launch profile.
Found by inspecting the real profiles: they hold dozens of different localhost:<port> origins
(36 and 22 in Preferences/History), because md-pdf picks a free port each launch and the daemon
port is ephemeral. Each new origin adds profile data and LOSES the app's localStorage (md-pdf's
recent files). Make the origin stable across launches and daemon restarts (a fixed/derived port
with a safe fallback if taken), and consider what a local process squatting that port could do;
say so in the report. Do not delete anything from the user's real profiles.

## 8. Path helpers in aerogel; no raw OS calls in md-pdf
pdf/src/main.zig hand-rolls fileExists, dirExists, realpath/getcwd resolving, /proc/self/exe
app-dir lookup and a raw-Linux-syscall pickFreePort. Move the reusable ones into a public
`aerogel.utils` (built on std / src-zig/platform, so portable), use them there, and leave md-pdf
with no `extern "c"` or std.os.linux at all (launcher and tests). Apply the same to other
minidesktop launchers only where the new helper is a direct replacement.

## 9. Finish pdf/AEROGEL_NOTES.md (user asked whether these were fixed)
Still open in the code as of 48bea54 (re-check each):
- #2 no public way to add middleware to aerogel.App (skip only if nothing needs it after 4; say so).
- #3 Config.validate rejects port 0 (reconcile with item 7).
- #5 pwa.findInstalledAppId returns the first installed app, ignoring origin; matters more with a
  shared profile. Also the daemon PWA path error noted in docs/daemon.md section 7.
- #6 Linux Landlock: landlock_add_rule result ignored; a regular-file path fails silently.
- #7 runtime/aerogel.zig: aerogel_allocator buffers passed as AG_BLOB_OWNED corrupt memory.
- #9 standalone first load: rejected 'null' origin connection and double load.
- #10 CLAUDE.md still names C# files that no longer exist; docs/new_microapp.md drift.
Then update AEROGEL_NOTES.md so each note is marked fixed, obsolete, or open with a reason.

## Check for item 1 (important)
Standalone apps share one profile. Chromium allows one browser process per profile, so a second
standalone app's chromium probably hands off to the first and exits at once. Now that aerogel
really exits when "its" browser exits, that may kill the second app's server under its open
window. Test two standalone apps (and the same app twice) concurrently, both close orders.
Fix it if so, with a test.

## 10. Clean up md-wallpaper's Zig (user feedback; do after it compiles with 5 and 8)
User: "md-wallpaper has a lot of code like this [hand-rolled where std would do], the
allocPrints can be simplified, wayland code looks too complicated and hard to read, x11 code is
directly calling linux code even when not necessary. Use direct linux calls only when necessary."
- src/outputs.zig is already done (typed std.json, commit 03032a0); use it as the taste guide.
- Everywhere in wallpaper/src and native/src: use std (std.Io, std.net, std.fs, std.mem readers/
  writers, std.fmt, std.json) or aerogel.utils instead of hand-written equivalents, std.os.linux
  and extern "c". Keep a direct syscall or libc call only where std has no way, with a one-line
  comment saying why (dlopen'd libraries are fine where they are the point).
- String building: simplify the allocPrint/bufPrint/append chains (one arena, print/join once,
  no intermediate dupes).
- wayland.zig: make it readable: named opcodes/interfaces, one small message reader/writer,
  one event handler per interface, no repeated offset arithmetic. Same for x11.zig's wire code.
- No behaviour change. Keep tests passing; add tests for the wire parsing before refactoring it
  where missing. Compare --detect output (Wayland, and X11 via DISPLAY with xwayland) before and
  after, and run the e2e test. Never run a wallpaper setter or edit user config.
- Own commit(s). Report line counts before and after.

## 11. md-dialog: reuse aerogel instead of reimplementing (user feedback; after 6 and 8)
User: "md-dialog can use code from aerogel to be DRY, it is reimplementing a lot of stuff for no
reason". Audit dialog/src (3.8k lines) against what aerogel offers and replace duplicates:
e.g. web_frontend.zig's own port picking, token generation, HTTP middleware/routes and
middleware insertion, launch transport (now the shared daemon via aerogel.client, with
standalone fallback), and fs_rpc.zig/fs_ops.zig vs the built-in fs capability (item 6) and
aerogel.utils (item 8). If aerogel lacks something generic (e.g. returning a result from a
daemon-hosted window to the waiting launcher process), add it to aerogel, portably, rather than
keeping a private copy. Keep: the CLI/zenity behaviour and exit codes, the UI abstraction
(core/spec/frontend independent of the UI; GTK stays swappable and is not forced to depend on
aerogel more than now), and all tests (25+). Report what was removed, what stays and why, line
counts before/after, and web dialog open time before/after. Own commit(s).

## Corrections from the user
- Item 11: md-dialog MAY import from aerogel freely (GTK side included). The "GTK is not forced
  to depend on aerogel" constraint is withdrawn; keep the UI swappable.
- Item 10: the user prefers importing system C headers/libraries (libwayland, libX11/Xrandr,
  libfuse) over reimplementing protocols. Dev packages are NOT installed yet and you must not
  install them. So do NOT refactor wayland.zig/x11.zig wire code; do the rest of item 10 and
  leave the protocol code for a later step.

## 12. Use the system libraries (dev packages are NOW installed; replaces the item 10 hold)
- md-wallpaper: replace the hand-written Wayland and X11 wire code with libwayland-client
  (xdg-output glue via wayland-scanner from /usr/share/wayland-protocols) and libX11 + libXrandr,
  imported through Zig 0.17.1's header translation in build.zig (check how 0.17.1 does it, e.g.
  b.addTranslateC; do not assume @cImport). Keep output discovery results identical (compare
  --detect on Wayland and on X11 via DISPLAY) and the CLI fallbacks. A missing libX11 on a
  Wayland-only system (or the reverse) should ideally not stop the program from starting: prefer
  dlopen with translated types if it stays simple, otherwise link and say so.
- md-archive: replace the hand-written FUSE protocol/mount code (fuse_proto.zig, fuse_mount.zig)
  with libfuse3 (low-level API). The filesystem logic, safety checks, passwords and multipart
  handling must behave the same; thread count and memory must not grow noticeably (report before
  and after, plus mount latency and read throughput). Run the existing tests including mounts;
  unmount everything you mount. 7-Zip stays as it is (C++ interface, needs the shim).
- Update READMEs with the build dependencies (Void package names: wayland-devel
  wayland-protocols libX11-devel libXrandr-devel fuse3-devel pkg-config). Own commits.
