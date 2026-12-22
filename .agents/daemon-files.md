You're continuing earlier work on aerogel's daemon mode, done by another agent. That work was verified, merged onto the file-grants branch, and committed. Read the current code before changing anything.

DO ONLY TASK 1 for now. Task 2 (non-blocking HTTP) is on hold until the user picks a design; it will follow in this session. Don't start it, and don't restructure acceptHttpConnections/handleConnection.

Where things stand:
- Work in /home/david/Projects/aerogel on branch `file-capability`. It's now at 105c7d8 and pushed to GitHub. The /home/david/Projects/aerogel-daemon worktree and the daemon-mode branch no longer exist.
- Read CLAUDE.md, docs/daemon.md (especially "Known Limitations") and docs/files.md first.
- The file-grant callbacks that native libraries use (`grant_file`/`revoke_file`) already go through per-app callback slots in src-zig/bridge/bridge.zig (`makeGrantFileCb`, `slot_grant_file_cbs`). In daemon mode, though, they return -1, because daemon-hosted apps get no FileGrants registry.
- Don't commit, push, or touch git config. Leave changes uncommitted; the lead verifies and commits them. No sudo. Don't install anything.

## Task 1: file grants in daemon mode
Daemon-hosted apps must get file grants (`/_aerogel/file/<token>`: Range GET/HEAD, atomic and append PUT) that are as isolated as the standalone ones.
- Give each daemon app its own FileGrants registry, created with the app and freed when the app is unloaded. Wire it into that app's bridge and into its routing on the sub_server, so that `/_aerogel/file/<token>` on `<slug>.localhost` only resolves that app's tokens. Another app's origin presenting a valid token must get 404, and that needs a test.
- Grants should be scoped to the window that asked for them where that's practical: revoke a window's grants when its target closes (Target.targetDestroyed / detached), and everything when the app unloads. If per-window scoping needs a protocol change, design it, document it, and implement at least per-app scoping plus revocation on app unload.
- Files passed as launch arguments (`aerogel launch --config X -- /path/file.pdf`, or however the client passes argv; check client.zig and protocol.zig) must reach the page with a grant, just as in standalone mode (see how minidesktop's pdf launcher calls `app.files.?.grantWithInfo`, in /home/david/Projects/minidesktop/pdf/src/main.zig). Decide whether the daemon grants them while handling the launch (preferred: the launcher never touches the registry across processes) and put tokens in launchArgs. Document the API.
- The launcher's path must be resolved and opened against the CLIENT's credentials and cwd, not the daemon's, so a launcher can't make the daemon grant a file the client couldn't read. The daemon runs as the same uid, but cwd differs, so resolve relative paths client-side and send absolute ones. The daemon must stat or open the file itself and reject what isn't a regular file.

## Task 2: don't block the event loop on HTTP
Right now `acceptHttpConnections` calls `handleConnection` synchronously on the loop thread, so a slow client or a big file transfer freezes every window. File grants make this worse: they serve multi-GB PDFs.
- Normal page and asset requests can stay on the loop if they're small and bounded. Long transfers (file-grant GET/PUT bodies, large static files) must not block the loop or other connections.
- Pick the smallest design that's correct, and justify it. For example, non-blocking sockets with POLLOUT-driven writes from pread (zero copy, keeps the 1-thread model), or a tiny bounded worker pool (2 threads, small explicit stacks) just for file I/O. Keep memory and thread counts low (currently 2 threads and about 3 MB RSS with 1 app). Report the new numbers.
- A client that stalls (stops reading) must not stall others, and must time out eventually.
- Standalone mode must keep working.

## Verify (report actual output)
- `zig build` and `zig build test --summary all`, all passing, including new tests for:
  - grants isolated across app origins (404)
  - revocation on window close and on app unload
  - launch-argument files getting tokens
  - (the stalled-reader test belongs to Task 2: skip it for now)
- Live, with /usr/bin/chromium, your own --socket, and an isolated XDG_DATA_HOME:
  - launch a daemon app with a file argument
  - fetch ranges of a large sparse file (1 GiB) from the page through the grant
  - cold, warm and reuse launch times (now 490 / 96 / 6 ms; must not regress noticeably)
  - threads and RSS idle and with 1 app
- Shut down every daemon and Chromium you start. Kill only processes you started.

## Report back
Concise: design decisions and why, files changed, test output, the before/after numbers, and what's left undone. Also update docs/daemon.md and docs/files.md, and remove the limitations you fixed.
