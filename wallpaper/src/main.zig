//! md-wallpaper launcher. Opens the web bundle (web/) in an aerogel window
//! through the shared daemon. Images named on the command line are granted to
//! the page read-only; nothing else is exposed to it.

const std = @import("std");
const aerogel = @import("aerogel");

const usage =
    \\Usage: md-wallpaper [image...]
    \\
    \\Image viewer and wallpaper layout previewer. With image arguments, those
    \\files open read-only in the viewer. Without arguments, click "Open folder".
    \\
    \\Environment:
    \\  MD_WALLPAPER_APP_DIR  Directory holding aerogel.cfg.json and index.html
    \\
;

fn fileExists(io: std.Io, path: []const u8) bool {
    var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return false;
    f.close(io);
    return true;
}

/// The bundle is `share/md-wallpaper` after `make install`, or `dist/` in a checkout.
fn resolveAppDir(arena: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ![]const u8 {
    if (env.get("MD_WALLPAPER_APP_DIR")) |override| {
        if (override.len > 0 and fileExists(io, try std.fs.path.join(arena, &.{ override, "index.html" }))) {
            return try std.fs.path.resolve(arena, &.{override});
        }
    }
    if (std.process.executablePathAlloc(io, arena)) |exe| {
        const exe_dir = std.fs.path.dirname(exe) orelse ".";
        const candidates = [_][]const u8{
            try std.fs.path.join(arena, &.{ exe_dir, "..", "share", "md-wallpaper" }),
            try std.fs.path.join(arena, &.{ exe_dir, "..", "..", "dist" }),
        };
        for (candidates) |cand| {
            if (fileExists(io, try std.fs.path.join(arena, &.{ cand, "index.html" }))) {
                return try std.fs.path.resolve(arena, &.{cand});
            }
        }
    } else |_| {}
    if (fileExists(io, "dist/index.html")) return try std.fs.path.resolve(arena, &.{"dist"});
    return error.AppAssetsNotFound;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var args = try init.minimal.args.iterateAllocator(arena);
    defer args.deinit();
    _ = args.next(); // argv[0]

    var files: std.ArrayList(aerogel.client.LaunchFileRequest) = .empty;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            std.debug.print("{s}", .{usage});
            return;
        }
        if (std.mem.startsWith(u8, arg, "-")) {
            std.debug.print("md-wallpaper: unknown option '{s}'\n{s}", .{ arg, usage });
            return error.UnknownOption;
        }
        try files.append(arena, .{ .path = arg, .access = .read });
    }

    const app_dir = resolveAppDir(arena, init.io, init.environ_map) catch {
        std.debug.print("md-wallpaper: cannot find the web bundle (run `make install`)\n", .{});
        return error.AppAssetsNotFound;
    };
    const config_path = try std.fs.path.join(arena, &.{ app_dir, "aerogel.cfg.json" });

    var res = try aerogel.client.launch(init, .{
        .config_path = config_path,
        .app_dir = app_dir,
        .files = files.items,
    });
    defer res.deinit(gpa);
}
