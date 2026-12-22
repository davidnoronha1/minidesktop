# Task: md-wallpaper uses std instead of raw Linux/C calls (only /home/david/Projects/minidesktop/wallpaper/)
User: direct Linux calls only when necessary; the allocPrint/append chains can be simpler.
Still raw: src/main.zig and src/session.zig (std.os.linux: statx, socket, getpid, mkdirat,
openat; extern "c" realpath/readlink/getcwd) and native/src/main.zig. Replace with std (read the
0.17.1 std source for std.Io.Dir/File/net/process); where std has no way keep the call with a
one-line comment saying why. Simplify string building (one arena, print once, no intermediate
dupes). Do not use aerogel.utils yet (the submodule does not have it). Do not touch
src/wayland.zig, src/x11.zig (done) or parsing in src/outputs.zig. No behaviour change: record
`--detect` (Wayland, and DISPLAY=:0 with WAYLAND_DISPLAY unset) before and after, run tests and
scripts/e2e_test.py. Never run a wallpaper setter or edit user config. Report line counts.
