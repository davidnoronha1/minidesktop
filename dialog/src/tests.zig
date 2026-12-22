// Root file aggregating unit tests from all modules.
test {
    _ = @import("spec.zig");
    _ = @import("core.zig");
    _ = @import("fs_ops.zig");
    _ = @import("fs_rpc.zig");
}
