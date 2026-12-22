# Task: md-archive uses libfuse3 (only /home/david/Projects/minidesktop/archive/, not vendor/)
Replace the hand-written FUSE protocol and mount code (src/fuse_proto.zig, src/fuse_mount.zig,
and the request loop parts of src/fuse_fs.zig) with libfuse3's low-level API (fuse3-devel is
installed; import headers through Zig 0.17.1 header translation in build.zig, e.g.
b.addTranslateC; if a macro or bitfield does not translate, use a tiny C shim). 7-Zip stays.
Filesystem behaviour, safety checks, passwords, multipart handling, caching and lazy unmount
must be the same. First run the existing tests and record memory, thread count, mount latency
and read throughput; compare afterwards (no noticeable growth). Test real mounts and unmount
them. Add build deps to README (fuse3-devel pkg-config).
