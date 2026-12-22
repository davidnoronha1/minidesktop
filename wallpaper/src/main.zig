//! Thin launcher for md-wallpaper.
//! Parses CLI args, discovers outputs & gdk-pixbuf loaders before Landlock,
//! exposes `/_mdwp/init`, `/_mdwp/outputs`, and `/_mdwp/rendered`, and starts
//! aerogel with a read-only Landlock sandbox scoped to the chosen folder(s).

const std = @import("std");
const aerogel = @import("aerogel");
const outputs_mod = @import("outputs.zig");
const pixbuf_mod = @import("pixbuf.zig");
const session_mod = @import("session.zig");

const PATH_MAX: usize = 4096;

extern "c" fn realpath(path: [*:0]const u8, resolved_path: [*]u8) ?[*:0]u8;
extern "c" fn readlink(path: [*:0]const u8, buf: [*]u8, bufsiz: usize) isize;
extern "c" fn getcwd(buf: [*]u8, size: usize) ?[*:0]u8;

const ExplicitImage = struct {
    path: []const u8,
    name: []const u8,
    token: []const u8,
    size: u64,
    format: []const u8,
    swaybgOk: bool,
};

const OutputJson = struct {
    name: []const u8,
    x: i32,
    y: i32,
    logicalWidth: u32,
    logicalHeight: u32,
    scale: f64,
    bufferWidth: u32,
    bufferHeight: u32,
    make: []const u8,
    model: []const u8,
};

const LaunchContext = struct {
    alloc: std.mem.Allocator,
    io: std.Io,
    dir: []const u8,
    initial_image: ?[]const u8,
    initial_token: ?[]const u8,
    extra_images: []const ExplicitImage,
    output_source: []const u8,
    outputs: []const OutputJson,
    session: session_mod.SessionInfo,
    backends: []const session_mod.BackendStatus,
    supported_exts: []const []const u8,
    supported_csv: []const u8,
    default_color: []const u8,
    t0_ns: i64,
    env: *const std.process.Environ.Map,
};

fn convertOutputs(alloc: std.mem.Allocator, src: []const outputs_mod.OutputInfo) ![]OutputJson {
    const out = try alloc.alloc(OutputJson, src.len);
    for (src, 0..) |o, i| {
        out[i] = .{
            .name = o.name,
            .x = o.x,
            .y = o.y,
            .logicalWidth = o.logical_width,
            .logicalHeight = o.logical_height,
            .scale = o.scale,
            .bufferWidth = o.buffer_width,
            .bufferHeight = o.buffer_height,
            .make = o.make,
            .model = o.model,
        };
    }
    return out;
}

fn mdWpRoutesMiddleware(
    ctx: ?*anyopaque,
    req: *aerogel.Request,
    res: *aerogel.Response,
    next: *const aerogel.Next,
) anyerror!void {
    const lctx: *LaunchContext = @ptrCast(@alignCast(ctx.?));
    if (!std.mem.eql(u8, req.method, "GET")) return next.run();

    if (std.mem.eql(u8, req.path, "/_mdwp/init")) {
        const InitPayload = struct {
            dir: []const u8,
            initialImage: ?[]const u8,
            initialToken: ?[]const u8,
            extraImages: []const ExplicitImage,
            outputSource: []const u8,
            outputs: []const OutputJson,
            session: session_mod.SessionInfo,
            backends: []const session_mod.BackendStatus,
            swaybgFormats: []const []const u8,
            swaybgFormatsCsv: []const u8,
            defaultColor: []const u8,
            launchNs: i64,
        };
        try res.json(InitPayload{
            .dir = lctx.dir,
            .initialImage = lctx.initial_image,
            .initialToken = lctx.initial_token,
            .extraImages = lctx.extra_images,
            .outputSource = lctx.output_source,
            .outputs = lctx.outputs,
            .session = lctx.session,
            .backends = lctx.backends,
            .swaybgFormats = lctx.supported_exts,
            .swaybgFormatsCsv = lctx.supported_csv,
            .defaultColor = lctx.default_color,
            .launchNs = lctx.t0_ns,
        });
        return;
    }

    if (std.mem.eql(u8, req.path, "/_mdwp/outputs")) {
        var tmp_arena = std.heap.ArenaAllocator.init(lctx.alloc);
        defer tmp_arena.deinit();
        const ta = tmp_arena.allocator();
        const disc = outputs_mod.discover(ta, lctx.io, lctx.env);
        const list = try convertOutputs(ta, disc.outputs);
        const Payload = struct {
            outputSource: []const u8,
            outputs: []const OutputJson,
        };
        try res.json(Payload{
            .outputSource = disc.source,
            .outputs = list,
        });
        return;
    }

    if (std.mem.eql(u8, req.path, "/_mdwp/rendered")) {
        const now_ns: i64 = @intCast(std.Io.Clock.awake.now(lctx.io).toNanoseconds());
        const elapsed_ms = @as(f64, @floatFromInt(now_ns - lctx.t0_ns)) / 1_000_000.0;
        std.debug.print("[md-wallpaper] cold-start to first render: {d:.1} ms\n", .{elapsed_ms});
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

fn isDirPath(path: []const u8) bool {
    if (path.len >= PATH_MAX) return false;
    var buf: [PATH_MAX]u8 = undefined;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const linux = std.os.linux;
    var st: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, @ptrCast(&buf), 0, .{ .TYPE = true }, &st);
    if (linux.errno(rc) != .SUCCESS) return false;
    return linux.S.ISDIR(@intCast(st.mode));
}

fn resolveAbsPath(alloc: std.mem.Allocator, raw_arg: []const u8) ![]const u8 {
    if (raw_arg.len >= PATH_MAX) return error.NameTooLong;
    var path_buf: [PATH_MAX]u8 = undefined;
    @memcpy(path_buf[0..raw_arg.len], raw_arg);
    path_buf[raw_arg.len] = 0;

    var real_buf: [PATH_MAX]u8 = undefined;
    if (realpath(@ptrCast(&path_buf), &real_buf)) |p| {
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

fn resolveAppDir(alloc: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ![]const u8 {
    if (env.get("MD_WALLPAPER_APP_DIR")) |override| {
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
            try std.fs.path.join(alloc, &.{ exe_dir, "..", "share", "md-wallpaper" }),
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

fn defaultDir(alloc: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map) ![]const u8 {
    if (env.get("HOME")) |home| {
        const wp = try std.fs.path.join(alloc, &.{ home, "Pictures", "Wallpapers" });
        if (dirExists(io, wp)) return wp;
        const pics = try std.fs.path.join(alloc, &.{ home, "Pictures" });
        if (dirExists(io, pics)) return pics;
        return try alloc.dupe(u8, home);
    }
    return try alloc.dupe(u8, ".");
}

fn containsStr(items: []const []const u8, needle: []const u8) bool {
    for (items) |it| {
        if (std.mem.eql(u8, it, needle)) return true;
    }
    return false;
}

fn pickFreePort() u16 {
    const linux = std.os.linux;
    const sock_rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(sock_rc) != .SUCCESS) return 5190;
    const fd: c_int = @intCast(sock_rc);
    defer _ = std.c.close(fd);

    var addr = linux.sockaddr.in{
        .port = 0,
        .addr = @bitCast([4]u8{ 127, 0, 0, 1 }),
    };
    var len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), len)) != .SUCCESS) return 5190;
    if (linux.errno(linux.getsockname(fd, @ptrCast(&addr), &len)) != .SUCCESS) return 5190;
    const port = std.mem.bigToNative(u16, addr.port);
    return if (port == 0) 5190 else port;
}

fn extSupported(supported: []const []const u8, ext_with_dot: []const u8) bool {
    const clean = if (ext_with_dot.len > 0 and ext_with_dot[0] == '.') ext_with_dot[1..] else ext_with_dot;
    for (supported) |s| {
        if (std.ascii.eqlIgnoreCase(s, clean)) return true;
    }
    return false;
}

fn writeAllFd(fd: c_int, data: []const u8) void {
    var off: usize = 0;
    while (off < data.len) {
        const rc = std.c.write(fd, data.ptr + off, data.len - off);
        if (rc <= 0) return;
        off += @intCast(rc);
    }
}

fn printUsage() void {
    std.debug.print(
        \\Usage: md-wallpaper [options] [image | directory]...
        \\
        \\Preview wallpaper modes accurately for your compositor/desktop and copy
        \\the exact command plus autostart/config snippet. Defaults to
        \\~/Pictures/Wallpapers (if it exists) or ~/Pictures.
        \\
        \\Options:
        \\  --help, -h       Show this help message
        \\  --color HEX      Initial background color (default: #1e1e2e)
        \\  --detect         Print detected session, backends, and outputs as JSON
        \\  --no-sandbox     Disable Landlock filesystem sandboxing (for debugging)
        \\  --no-browser     Start host server without launching a browser window
        \\
        \\Environment:
        \\  MD_WALLPAPER_APP_DIR   Override path to the web bundle and native module
        \\
    , .{});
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

    var raw_targets: std.ArrayList([]const u8) = .empty;
    var sandbox_enabled = true;
    var launch_browser = true;
    var detect_only = false;
    var default_color: []const u8 = "#1e1e2e";

    while (args_iter.next()) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            printUsage();
            return;
        } else if (std.mem.eql(u8, arg, "--no-sandbox")) {
            sandbox_enabled = false;
        } else if (std.mem.eql(u8, arg, "--no-browser")) {
            launch_browser = false;
        } else if (std.mem.eql(u8, arg, "--detect")) {
            detect_only = true;
        } else if (std.mem.eql(u8, arg, "--color")) {
            if (args_iter.next()) |c| {
                default_color = try arena.dupe(u8, c);
            }
        } else {
            try raw_targets.append(arena, try arena.dupe(u8, arg));
        }
    }

    if (detect_only) {
        const det_disc = outputs_mod.discover(arena, init.io, init.environ_map);
        const det_outputs = try convertOutputs(arena, det_disc.outputs);
        const det_session = session_mod.detectSession(init.environ_map);
        const det_backends = try session_mod.detectBackends(arena, init.environ_map);
        const DetectPayload = struct {
            session: session_mod.SessionInfo,
            backends: []const session_mod.BackendStatus,
            outputSource: []const u8,
            outputs: []const OutputJson,
        };
        const payload = DetectPayload{
            .session = det_session,
            .backends = det_backends,
            .outputSource = det_disc.source,
            .outputs = det_outputs,
        };
        const out = try std.fmt.allocPrint(arena, "{f}\n", .{std.json.fmt(payload, .{})});
        writeAllFd(1, out);
        return;
    }

    const app_dir = resolveAppDir(arena, init.io, init.environ_map) catch {
        std.debug.print("md-wallpaper: could not locate web assets (dist/ or ~/.local/share/md-wallpaper). Run `make` or set MD_WALLPAPER_APP_DIR.\n", .{});
        return error.AppAssetsNotFound;
    };

    const native_lib = try std.fs.path.join(arena, &.{ app_dir, "native", "libnative.so" });
    if (!fileExists(init.io, native_lib)) {
        std.debug.print("md-wallpaper: missing native module at {s}\n", .{native_lib});
        return error.NativeLibraryNotFound;
    }

    // Resolve targets into a primary directory + optional initial image + optional explicit list.
    var read_roots: std.ArrayList([]const u8) = .empty;
    try read_roots.append(arena, app_dir);

    var primary_dir: ?[]const u8 = null;
    var initial_image: ?[]const u8 = null;
    var explicit_paths: std.ArrayList([]const u8) = .empty;

    if (raw_targets.items.len == 0) {
        const d = try defaultDir(arena, init.io, init.environ_map);
        primary_dir = try resolveAbsPath(arena, d);
    } else {
        for (raw_targets.items) |raw| {
            const abs = try resolveAbsPath(arena, raw);
            if (isDirPath(abs)) {
                if (primary_dir == null) primary_dir = abs;
                if (!containsStr(read_roots.items, abs)) try read_roots.append(arena, abs);
            } else {
                const parent = std.fs.path.dirname(abs) orelse ".";
                if (primary_dir == null) primary_dir = parent;
                if (!containsStr(read_roots.items, parent)) try read_roots.append(arena, parent);
                try explicit_paths.append(arena, abs);
            }
        }
        // Single image argument opens straight into preview.
        if (raw_targets.items.len == 1 and explicit_paths.items.len == 1) {
            initial_image = explicit_paths.items[0];
        }
    }

    const chosen_dir = primary_dir orelse try defaultDir(arena, init.io, init.environ_map);
    if (!containsStr(read_roots.items, chosen_dir)) {
        try read_roots.append(arena, chosen_dir);
    }

    // Probe session, backends, outputs, and installed gdk-pixbuf loaders
    // BEFORE Landlock locks down the process.
    const session_info = session_mod.detectSession(init.environ_map);
    const backends = try session_mod.detectBackends(arena, init.environ_map);
    const disc = outputs_mod.discover(arena, init.io, init.environ_map);
    const out_json = try convertOutputs(arena, disc.outputs);
    const supported_exts = try pixbuf_mod.detectSupportedExtensions(arena, init.io, init.environ_map);
    const supported_csv = try std.mem.join(arena, ",", supported_exts);

    var ctx = LaunchContext{
        .alloc = gpa,
        .io = init.io,
        .dir = chosen_dir,
        .initial_image = initial_image,
        .initial_token = null,
        .extra_images = &.{},
        .output_source = disc.source,
        .outputs = out_json,
        .session = session_info,
        .backends = backends,
        .supported_exts = supported_exts,
        .supported_csv = supported_csv,
        .default_color = default_color,
        .t0_ns = t0_ns,
        .env = init.environ_map,
    };

    const load_libs = [_][]const u8{native_lib};
    const allowed_fns = [_][]const u8{ "list_images", "revoke_tokens" };
    const allowed_paths = [_][]const u8{app_dir};
    const write_roots = [_][]const u8{};

    const app = try aerogel.App.init(init, .{
        .config = .{
            .appId = "org.minidesktop.wallpaper",
            .appName = "md-wallpaper",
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
                .csp = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; connect-src 'self' ws://localhost:* ws://127.0.0.1:* http://localhost:* http://127.0.0.1:*; manifest-src 'self'; base-uri 'none'; form-action 'none';",
                .sandbox = .{
                    .enabled = sandbox_enabled,
                    .allowSubprocess = false,
                    .filesystem = .{
                        .allowRead = read_roots.items,
                        .allowWrite = &write_roots,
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

    // Grant any explicit CLI image files read-only right away so preview loads with zero extra RPC.
    if (initial_image) |fp| {
        if (app.files.?.grantWithInfo(fp, .{ .read = true, .write = false })) |info| {
            defer app.allocator.free(info.path);
            ctx.initial_image = try arena.dupe(u8, info.path);
            ctx.initial_token = try arena.dupe(u8, info.token[0..]);
        } else |err| {
            std.debug.print("md-wallpaper: failed to grant '{s}': {any}\n", .{ fp, err });
        }
    }

    if (explicit_paths.items.len > 1) {
        var extras: std.ArrayList(ExplicitImage) = .empty;
        for (explicit_paths.items) |fp| {
            if (app.files.?.grantWithInfo(fp, .{ .read = true, .write = false })) |info| {
                defer app.allocator.free(info.path);
                const ext = std.fs.path.extension(info.path);
                const clean = if (ext.len > 0 and ext[0] == '.') ext[1..] else ext;
                const fmt = try arena.alloc(u8, clean.len);
                _ = std.ascii.lowerString(fmt, clean);
                try extras.append(arena, .{
                    .path = try arena.dupe(u8, info.path),
                    .name = try arena.dupe(u8, std.fs.path.basename(info.path)),
                    .token = try arena.dupe(u8, info.token[0..]),
                    .size = info.identity.size,
                    .format = fmt,
                    .swaybgOk = extSupported(supported_exts, ext),
                });
            } else |_| {}
        }
        ctx.extra_images = extras.items;
    }

    const srv = app.server.?;
    const insert_idx: usize = blk: {
        for (srv.middlewares.items, 0..) |mw, i| {
            if (std.mem.eql(u8, mw.name, "file_server")) break :blk i;
        }
        break :blk srv.middlewares.items.len;
    };
    try srv.middlewares.insert(insert_idx, .{
        .name = "md_wp_routes",
        .ctx = &ctx,
        .handler = mdWpRoutesMiddleware,
    });

    try app.run();
}
