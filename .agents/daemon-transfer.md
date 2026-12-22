Task 1 (file grants in daemon mode) is done or being checked by the lead. Don't redo it. First run `git status` and `git diff` in /home/david/Projects/aerogel to see your uncommitted Task 1 changes. Keep them, and fix them if the portability rules below catch anything. Same ground rules as before: work in /home/david/Projects/aerogel (branch file-capability); don't commit, push, or touch git config; no sudo; install nothing; kill only processes you start.

The user has approved the design below. Implement it as specified, and if something in it turns out to be wrong, explain why rather than quietly diverging.

## Overriding constraint: portability, for ALL of aerogel
aerogel as a whole (standalone mode, bridge, files, sandbox, packaging, the daemon) is platform independent and must be EASY to port to macOS, BSD and Windows. This is not just about the daemon.
- Outside the platform layer, aerogel code must never make an OS-specific call directly: no `std.os.linux`, no `std.os.windows`, no raw `posix.*` syscalls, no `/proc`, no `builtin.os.tag` switches for behavior.
- Create ONE platform layer for all of aerogel at `src-zig/platform/`, grown out of the existing `src-zig/util/platform.zig`, which moves in. `src-zig/platform/platform.zig` re-exports the modules and picks backends at comptime. Split it by area, each area a module with `linux`, `posix` (generic fallback; macOS/BSD use it for now) and `windows` backends where they differ:
  - `event`: poll many fds/sockets, plus the loop wake signal
  - `fs`: open without following symlinks, file identity, pread, send-file slice, atomic replace + durable sync, copy range, private dirs
  - `ipc`: local control socket, peer-is-same-user check, single-instance lock
  - `process`: detached spawn, browser spawn with CDP pipes (existing code), environment and runtime/cache/temp dirs
  - `dynlib`: loading native modules (std.DynLib where it works; a small LoadLibraryW/GetProcAddress/FreeLibrary shim on Windows)
  - `sandbox`: Landlock on Linux (move security/sandbox.zig's syscalls here); elsewhere an explicit "not sandboxed" backend that reports so and never pretends
  - `shortcuts`: the existing desktop-shortcut code
  - `random`: getrandom or the OS equivalent
- Every function has a generic fallback where one is possible, so a new OS works on fallbacks first.
- Migrate EVERY current OS-specific call site into the layer. They are in: files/grants.zig (about 46 uses, including your Task 1 changes), security/sandbox.zig (about 30), package.zig, tool.zig, packager.zig, bridge/http_mount.zig, config.zig, util/platform.zig, and daemon/ (socket_util.zig: AF_UNIX under XDG_RUNTIME_DIR, SO_PEERCRED, statx, flock, getrandom, symlink checks; daemon.zig: eventfd; client.zig: setsid and flock autostart). Run `git grep -n -E 'std\.os\.linux|linux\.|std\.os\.windows|posix\.[a-z]+\(|/proc/|builtin\.os\.tag' src-zig` at the end and report what's left outside src-zig/platform/. Anything left must be justified, such as purely informational logging.
- Behavior in standalone mode must not change. Existing tests must keep passing.

Backends to use for each piece:

| Piece | Linux | macOS / BSD (posix) | Windows | Generic fallback |
|---|---|---|---|---|
| Wait for many fds/sockets | poll | poll | WSAPoll | poll |
| Wake the loop from a worker | eventfd | pipe | loopback socket pair | pipe |
| Send a file slice | sendfile | BSD sendfile (macOS signature differs from FreeBSD) | TransmitFile | pread + write with one 256 KB buffer |
| Control channel | AF_UNIX in $XDG_RUNTIME_DIR | AF_UNIX in a private per-user temp dir | AF_UNIX (Win10+) or a named pipe | AF_UNIX |
| Peer is the same user | SO_PEERCRED | getpeereid | named-pipe client token, or socket ACL | refuse unless the socket dir is private |
| One daemon only + detached start | flock + setsid | same | named mutex + DETACHED_PROCESS | flock + setsid |
| Atomic save | rename + fsync | rename + F_FULLFSYNC on macOS | ReplaceFileW / MoveFileExW(REPLACE_EXISTING) | rename + fsync |
| File identity (grants) | dev + inode | dev + inode | volume serial + file index | dev + inode |
| Sandbox | Landlock (existing) | none (reported) | none (reported) | none |

For Windows, implement what's straightforward. Any part you can't verify here should still compile, be clearly marked, and return error.Unsupported rather than silently doing something unsafe.

## Order of work
A. The platform layer, the migration of all of aerogel onto it, and the cross-platform build fixes below. Keep this a separate, self-contained set of changes (no behavior change), so it can be committed on its own before B.
B. Task 2 below, built only on the platform layer.

## Task 2: no transfer can block the loop
Today `acceptHttpConnections` calls `handleConnection` synchronously on the loop thread, so a slow client or a big file freezes every window. Required design:
1. **Non-blocking connections in the existing poll loop.** Each HTTP connection is a small state record (reading headers / sending / receiving body), a few hundred bytes plus an ~8 KB header buffer. The loop advances whichever connections are ready. You need a small non-blocking HTTP/1.1 parser and response writer for the daemon path only (std.http.Server is blocking). Keep it minimal and well tested. Standalone (non-daemon) mode keeps the current server unchanged.
2. **Small responses** (pages, assets, bridge endpoints) are produced and written right away. If a write is short, the remainder waits for POLLOUT; never block.
3. **File-grant GET/HEAD (and large static files)**: hold an open file, offset and bytes remaining. On each POLLOUT, send at most 256 KB with the platform's send-file-slice, then return to the loop so other connections take turns. Hint read-ahead (posix_fadvise WILLNEED on the next slice where available; no-op elsewhere). Memory must not grow with file size.
4. **File-grant PUT (atomic and append saves)**: read the body as it arrives, in chunks, writing to the temp file. The final fsync + atomic rename (or the append's copy_file_range and verification) runs on ONE save worker thread, started on the first save and exiting after ~5 s idle, with an explicit 64 KB stack. It posts completion back to the loop through the wake mechanism, and the loop sends the response. Never more than one save worker.
5. **Deadlines**: every connection has a no-progress deadline (e.g. 30 s for headers, 60 s with no bytes moved mid-transfer), checked by the loop's existing timer sweep. A stalled reader or writer is closed and never stalls other connections.
6. Thread budget: 1 loop thread + per-app native workers (unchanged) + at most 1 save worker while saving. Report RSS idle, with 1 app, and during a large transfer.

## Cross-platform build errors (part of step A)
These predate the daemon. Fix:
- `zig build -Dtarget=x86_64-macos` and `aarch64-macos`: src-zig/util/platform.zig:438 (`[*]u8` vs `[*:0]const u8`), and src-zig/native.zig:143 (`@ptrCast increases pointer alignment`).
- `zig build -Dtarget=x86_64-windows`: src-zig/app.zig:65 (`expected *anyopaque, found comptime_int`); and std.DynLib being unsupported on Windows. Add a tiny aerogel shim over LoadLibraryW/GetProcAddress/FreeLibrary for native modules on Windows, keeping std.DynLib elsewhere.
- Then fix whatever else these targets surface, until `zig build -Dtarget=x86_64-macos`, `aarch64-macos`, `x86_64-windows` and `x86_64-freebsd` all compile. Landlock and other Linux-only features must be comptime-gated, not stubbed in a way that pretends to sandbox.

## Verify (report actual output)
- `zig build` and `zig build test --summary all`, all passing, with new tests for:
  - the HTTP parser (pipelining, partial headers, bad requests, header limits)
  - sliced sendfile and fallback equivalence (byte-identical ranges)
  - a stalled reader not blocking a second request
  - deadline expiry
  - the save worker starting and exiting
  - each platform interface fallback (run the posix fallbacks on Linux too)
- Cross-compiles: `zig build -Dtarget=x86_64-macos`, `aarch64-macos`, `x86_64-windows`, `x86_64-freebsd`, all succeeding.
- Live, with /usr/bin/chromium, your own --socket, and an isolated XDG_DATA_HOME:
  - a daemon app reading a 1 GiB sparse file through a grant, by Range and in full, while a second window stays responsive (measure a bridge round-trip in window 2 during the transfer)
  - a stalled client (connect, request a big file, never read) while other windows keep working
  - a save while transferring
  - cold, warm and reuse launch times (now 490 / 96 / 6 ms; no noticeable regression)
  - threads and RSS idle, with 1 app, and mid-transfer
- Shut down every daemon and Chromium you start.

## Report back
Concise:
- the platform layer: modules, functions, and which backends implement each
- the final git grep result for OS-specific calls outside src-zig/platform/
- what changed and why, and the files changed in step A and in step B, listed separately
- test output, cross-compile results, live numbers
- anything left undone or unverifiable on Linux (especially Windows)
Update docs/daemon.md (architecture, Known Limitations), and add docs/platform.md (the layer, its backends, and how to port aerogel to a new OS). Point CLAUDE.md at the rule: OS-specific code only in src-zig/platform/.
