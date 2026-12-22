RESUMING. You worked on this earlier in this conversation. Since then a different agent (opencode) continued the work and was paused mid-edit, so files may be half-done and may not build. First re-read the current state of every relevant file and get it building, then finish the spec below. It supersedes earlier instructions where they differ.

---

Follow-up on aerogel's daemon mode. Work ONLY in the git worktree /home/david/Projects/aerogel-daemon (branch `daemon-mode`, changes uncommitted because git has no identity; leave them uncommitted and never push). Don't touch /home/david/Projects/aerogel. No sudo. Read docs/daemon.md and CLAUDE.md there first. The user wants aerogel to stay a very thin host. Measured with /proc/<pid>/smaps and /proc/<pid>/task on the current build:

- Launchers autostart the sibling `aerogel` binary, which is the 30 MB Debug build (same as aerogel-debug); aerogel-prod is 722 KB. Prod daemon RSS: 2.7 MB idle, 9.1 MB with one bridge_demo app loaded, about +0.25 MB per extra window.
- 7 threads with one window: main poll loop (control socket + idle timer), HTTP accept (io.concurrent runHttpServer), CDP pipe reader, the app's native worker, one thread per bridge WebSocket connection (http_server.zig `tasks.concurrent(handleConnectionWorker)`), and 2 idle std.Io.Threaded pool threads left after serving HTTP.
- About 1.8 MB is dirty thread stacks: Zig's default stack is 16 MB, and util/compress.zig gzips on every request with `.best` and the flate window plus compressor on the stack.
- demos/bridge_demo/native/libnative.so is a Debug build (10 MB, 2 MB code RSS) with a 256 KB `.tdata` (thread-local) segment. Every thread that touches it gets a copy; probably a thread-local arena in runtime/aerogel.zig. A 2.7 MB anon region (1.9 MB RSS) is probably that, but unconfirmed.

## Tasks
1. **Thread model: target 1 event-loop thread + 1 sandboxed worker per app with a native module.** Control socket, HTTP, WebSockets and the CDP pipe are all fd waits. Serve them from one epoll/poll loop (or an evented std.Io backend in Zig 0.17, if one is solid on Linux; evaluate and justify the choice). Native worker threads stay, since Landlock is per thread and native calls block. Give every thread you spawn an explicit small stack size. Standalone (non-daemon) mode must keep working. If the full event-loop rewrite is too big, do the safe parts (no idle pool leftovers, no thread per connection, small stacks) and document the rest.
2. **Memory**: precompress compressible static assets once (at load, or cached per file by mtime) instead of gzipping per request, and never put the compressor state on a thread stack. Find what the 2.7 MB anon region is and fix it. If it's the thread-local arena in the native SDK, make it lazily allocated or shared per worker, not .tdata. Build native modules in demos ReleaseSmall by default.
3. **Launcher binary**: the client autostart must start a release build of the daemon (prefer `aerogel-prod`, or make the plain `aerogel` target release by default and keep aerogel-debug as the debug one; justify the choice). Update docs.
4. **Security fix**: the `/tmp/aerogel-<uid>` fallback (when XDG_RUNTIME_DIR is unset) doesn't verify ownership. After creating it, lstat it: it must be a real directory (not a symlink) owned by euid with mode 0700, else refuse. Don't ignore chmod failures. Open daemon.log with O_NOFOLLOW. The client should also verify the daemon socket's peer uid (SO_PEERCRED) before sending a launch request.
5. Fix the pre-existing failing test `config.test.config: load and verify all demo project permissions`, which still points at `demo/aerogel.cfg.json` (moved to `demos/`).

## Verify (report actual output)
`zig build` and `zig build test` (all passing). Then live with /usr/bin/chromium: cold, warm and reuse launch times (before: 471 / 112 / 24 ms; must not regress noticeably), the daemon's thread count and RSS (from /proc) idle, with one app and with 3 windows, before vs. after. Use your own socket path via --socket, and shut down any daemon you start.

## Report back
Concise: what changed and why, before/after table (threads, RSS, binary sizes, launch times), test output, and anything left undone.
