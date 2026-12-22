const std = @import("std");
const aerogel = @import("aerogel");

const PATH_MAX: usize = 4096;

extern "c" fn realpath(path: [*:0]const u8, resolved_path: [*]u8) ?[*:0]u8;
extern "c" fn readlink(path: [*:0]const u8, buf: [*]u8, bufsiz: usize) isize;
extern "c" fn getcwd(buf: [*]u8, size: usize) ?[*:0]u8;

const LaunchContext = struct {
    io: std.Io,
    initial_file: ?[]const u8,
    initial_token: ?aerogel.FileToken = null,
    initial_etag: ?[]const u8 = null,
    initial_size: u64 = 0,
    initial_mtime_ms: i64 = 0,
    initial_mode: u32 = 0,
    t0_ns: i64,
};

var g_ctx: ?*LaunchContext = null;

/// Tiny route handler for `/_mdpdf/init` and `/_mdpdf/rendered`.
/// MIME fixes (`.mjs`, `.wasm`, `.ftl`, etc.) now live in aerogel's `mime.zig`.
fn mdPdfRoutesMiddleware(ctx: ?*anyopaque, req: *aerogel.Request, res: *aerogel.Response, next: *const aerogel.Next) anyerror!void {
    const lctx: *LaunchContext = @ptrCast(@alignCast(ctx.?));
    if (!std.mem.eql(u8, req.method, "GET")) return next.run();

    if (std.mem.eql(u8, req.path, "/_mdpdf/init")) {
        const InitPayload = struct {
            file: ?[]const u8,
            token: ?[]const u8,
            etag: ?[]const u8,
            size: u64,
            mtimeMs: i64,
            mode: u32,
            launchNs: i64,
        };
        const tok_slice: ?[]const u8 = if (lctx.initial_token) |*t| t[0..] else null;
        try res.json(InitPayload{
            .file = lctx.initial_file,
            .token = tok_slice,
            .etag = lctx.initial_etag,
            .size = lctx.initial_size,
            .mtimeMs = lctx.initial_mtime_ms,
            .mode = lctx.initial_mode,
            .launchNs = lctx.t0_ns,
        });
        return;
    }

    if (std.mem.eql(u8, req.path, "/_mdpdf/rendered")) {
        const now_ns: i64 = @intCast(std.Io.Clock.awake.now(lctx.io).toNanoseconds());
        const elapsed_ms = @as(f64, @floatFromInt(now_ns - lctx.t0_ns)) / 1_000_000.0;
        std.debug.print("[md-pdf] cold-start to first render: {d:.1} ms\n", .{elapsed_ms});
        try res.sendEmpty(204);
        return;
    }

    return next.run();
}

fn dirExists(io: std.Io, path: []const u8) bool {
    var d = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    d.close(io);
    return true;
}

fn fileExists(io: std.Io, path: []const u8) bool {
    var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return false;
    f.close(io);
    return true;
}

fn resolveAppDir(alloc: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ![]const u8 {
    if (env.get("MD_PDF_APP_DIR")) |override| {
        if (override.len > 0 and dirExists(io, override)) {
            return try std.fs.path.resolve(alloc, &.{override});
        }
    }

    var exe_buf: [PATH_MAX]u8 = undefined;
    const exe_len = readlink("/proc/self/exe", &exe_buf, exe_buf.len);
    if (exe_len > 0) {
        const exe_path = exe_buf[0..@intCast(exe_len)];
        const exe_dir = std.fs.path.dirname(exe_path) orelse ".";

        const candidates = [_][]const u8{
            try std.fs.path.join(alloc, &.{ exe_dir, "..", "share", "md-pdf" }),
            try std.fs.path.join(alloc, &.{ exe_dir, "..", "..", "dist" }),
        };
        for (candidates) |cand| {
            const idx = try std.fs.path.join(alloc, &.{ cand, "index.html" });
            if (fileExists(io, idx)) {
                return try std.fs.path.resolve(alloc, &.{cand});
            }
        }
    }

    if (fileExists(io, "dist/index.html")) {
        return try std.fs.path.resolve(alloc, &.{"dist"});
    }
    return error.AppAssetsNotFound;
}

fn resolveFileArg(alloc: std.mem.Allocator, raw_arg: []const u8) ![]const u8 {
    if (raw_arg.len >= PATH_MAX) return error.NameTooLong;
    var path_buf: [PATH_MAX]u8 = undefined;
    @memcpy(path_buf[0..raw_arg.len], raw_arg);
    path_buf[raw_arg.len] = 0;

    var real_buf: [PATH_MAX]u8 = undefined;
    const path_z: [*:0]const u8 = @ptrCast(&path_buf);
    if (realpath(path_z, &real_buf)) |p| {
        return try alloc.dupe(u8, std.mem.span(p));
    }
    if (std.fs.path.isAbsolute(raw_arg)) {
        return try alloc.dupe(u8, raw_arg);
    }
    var cwd_buf: [PATH_MAX]u8 = undefined;
    if (getcwd(&cwd_buf, cwd_buf.len)) |cwd_p| {
        return try std.fs.path.resolve(alloc, &.{ std.mem.span(cwd_p), raw_arg });
    }
    return try alloc.dupe(u8, raw_arg);
}

fn printUsage() void {
    std.debug.print(
        \\Usage: md-pdf [options] [file.pdf]
        \\
        \\Options:
        \\  --help, -h       Show this help message
        \\  --no-sandbox     Disable Landlock filesystem sandboxing (for debugging)
        \\  --no-browser     Start host server without launching a browser window
        \\
        \\Environment:
        \\  MD_PDF_APP_DIR   Override path to the md-pdf web bundle and native module
        \\
    , .{});
}

fn pickFreePort() u16 {
    const linux = std.os.linux;
    const sock_rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(sock_rc) != .SUCCESS) return 5189;
    const fd: c_int = @intCast(sock_rc);
    defer _ = std.c.close(fd);

    var addr = linux.sockaddr.in{
        .port = 0,
        .addr = @bitCast([4]u8{ 127, 0, 0, 1 }),
    };
    var len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), len)) != .SUCCESS) return 5189;
    if (linux.errno(linux.getsockname(fd, @ptrCast(&addr), &len)) != .SUCCESS) return 5189;
    const port = std.mem.bigToNative(u16, addr.port);
    return if (port == 0) 5189 else port;
}

pub fn main(init: std.process.Init) !void {
    const t0_ns: i64 = @intCast(std.Io.Clock.awake.now(init.io).toNanoseconds());
    const gpa = init.gpa;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var args_iter = try init.minimal.args.iterateAllocator(gpa);
    defer args_iter.deinit();
    _ = args_iter.next(); // argv[0]

    var file_arg: ?[]const u8 = null;
    var sandbox_enabled = true;
    var launch_browser = true;

    while (args_iter.next()) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            printUsage();
            return;
        } else if (std.mem.eql(u8, arg, "--no-sandbox")) {
            sandbox_enabled = false;
        } else if (std.mem.eql(u8, arg, "--no-browser")) {
            launch_browser = false;
        } else if (file_arg == null) {
            file_arg = try arena.dupe(u8, arg);
        }
    }

    const app_dir = resolveAppDir(arena, init.io, init.environ_map) catch {
        std.debug.print("md-pdf: could not locate web assets (dist/ or ~/.local/share/md-pdf). Run `make` or set MD_PDF_APP_DIR.\n", .{});
        return error.AppAssetsNotFound;
    };

    const native_lib = try std.fs.path.join(arena, &.{ app_dir, "native", "libnative.so" });
    if (!fileExists(init.io, native_lib)) {
        std.debug.print("md-pdf: missing native module at {s}\n", .{native_lib});
        return error.NativeLibraryNotFound;
    }

    const initial_file: ?[]const u8 = if (file_arg) |f| try resolveFileArg(arena, f) else null;

    var read_roots: std.ArrayList([]const u8) = .empty;
    var write_roots: std.ArrayList([]const u8) = .empty;
    try read_roots.append(arena, app_dir);

    if (initial_file) |fp| {
        const pdf_dir = std.fs.path.dirname(fp) orelse ".";
        try read_roots.append(arena, pdf_dir);
        try write_roots.append(arena, pdf_dir);
    } else {
        if (init.environ_map.get("HOME")) |home| {
            try read_roots.append(arena, home);
            try write_roots.append(arena, home);
        }
        try read_roots.append(arena, "/tmp");
        try write_roots.append(arena, "/tmp");
    }

    var ctx = LaunchContext{
        .io = init.io,
        .initial_file = initial_file,
        .t0_ns = t0_ns,
    };
    g_ctx = &ctx;

    const load_libs = [_][]const u8{native_lib};
    const allowed_fns = [_][]const u8{ "open_file", "revoke_file", "save_file", "stat_file" };
    const allowed_paths = [_][]const u8{app_dir};

    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "org.minidesktop.pdf",
            .appName = "md-pdf",
            .port = pickFreePort(),
            .fileServer = true,
            .appDirectory = app_dir,
            .loadLibrary = &load_libs,
            .allowedPaths = &allowed_paths,
            .launchBrowser = launch_browser,
            .browser = "chrome",
            .pwa = false,
            .permissions = .{
                .functions = &allowed_fns,
                .strictOrigin = true,
                .csp = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; media-src blob:; font-src 'self' data:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:* blob: data:; manifest-src 'self'; base-uri 'none'; form-action 'none';",
                .sandbox = .{
                    .enabled = sandbox_enabled,
                    .allowSubprocess = false,
                    .filesystem = .{
                        .allowRead = read_roots.items,
                        .allowWrite = write_roots.items,
                    },
                    .network = .{
                        .allowConnect = false,
                        .allowBind = false,
                    },
                },
            },
        },
        .working_dir = app_dir,
        .allow_embedded_package = false,
        .default_installer = false,
    });
    defer app.deinit();

    // Grant the CLI file via aerogel's file capability so the viewer starts
    // streaming byte ranges immediately with zero initial RPC round-trip.
    if (initial_file) |fp| {
        if (app.files.?.grantWithInfo(fp, .{ .read = true, .write = true })) |info| {
            defer app.allocator.free(info.path);
            var etag_buf: [96]u8 = undefined;
            ctx.initial_file = try arena.dupe(u8, info.path);
            ctx.initial_token = info.token;
            ctx.initial_etag = try arena.dupe(u8, info.identity.formatTag(&etag_buf));
            ctx.initial_size = info.identity.size;
            ctx.initial_mtime_ms = info.identity.mtimeMs();
            ctx.initial_mode = info.mode;
        } else |err| {
            std.debug.print("md-pdf: failed to grant '{s}': {any}\n", .{ fp, err });
        }
    }

    const srv = app.server.?;
    const insert_idx: usize = blk: {
        for (srv.middlewares.items, 0..) |mw, i| {
            if (std.mem.eql(u8, mw.name, "file_server")) break :blk i;
        }
        break :blk srv.middlewares.items.len;
    };
    try srv.middlewares.insert(insert_idx, .{
        .name = "md_pdf_routes",
        .ctx = &ctx,
        .handler = mdPdfRoutesMiddleware,
    });

    try app.run();
}
