# Task: aerogel learns of browser exit from an event, not by polling (repo /home/david/Projects/aerogel)
User: "why is aerogel polling browser_pid, there are better ways to be signalled".
Now: src-zig/bridge/bridge.zig waitForNativeCall does a timed wait (1 s / 200 ms) and calls
browserGone() -> platform.process.hasExited (waitpid WNOHANG). See also ExitWatch (grace logic
for handed-off windows: keep it behaving the same), app.zig, browser/launch.zig, and how the
CDP pipe reader already sees EOF.
Required: no periodic wake-ups while idle. Browser exit and page connect/disconnect wake the
waiter. For the process, block in a real wait (one small-stack waiter thread using a blocking
waitpid; WaitForSingleObject on Windows), behind src-zig/platform/ ONLY (pidfd/kqueue are fine
if simpler). Only when an ExitWatch grace deadline is pending may there be a timed wait, until
that deadline. No double reaping of the child. Stop/shutdown must still be prompt.
Check: zig build test; cross-compile x86_64-macos, aarch64-macos, x86_64-windows,
x86_64-freebsd (see docs/platform.md); no OS calls outside src-zig/platform/. Live, headless:
standalone exits when its browser is killed; show with strace -f -c or /proc context-switch
counts that an idle process no longer wakes periodically. Add tests.
