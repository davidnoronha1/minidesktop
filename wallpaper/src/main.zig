//! md-wallpaper: shows a wallpaper on every screen, on the layer behind all windows.
//!
//! Talks to the compositor directly, with md-layer-proxy's Wayland code, and hands it memory with the
//! picture. By default the picture is still: it is drawn once, its memory is freed as soon as the
//! compositor has read it, and the program sleeps until a screen changes. With --live it moves.

const std = @import("std");
const linux = std.os.linux;
const wayland = @import("wayland");
const wire = wayland.wire;
const Canvas = @import("Canvas.zig");
const Edit = @import("Edit.zig");
const priority = @import("priority.zig");
const Flowers = @import("Flowers.zig");
const Instance = @import("Instance.zig");
const Options = @import("Options.zig");
const Picture = @import("Picture.zig");
const Preview = @import("Preview.zig");
const Shader = @import("Shader.zig");
const Wall = @import("Wall.zig");

const alloc = std.heap.smp_allocator;

const Buffer = struct {
    /// 0 until the compositor has accepted a dmabuf.
    id: u32 = 0,
    /// The request to accept it, until then.
    params: u32 = 0,
    /// Our own descriptor of the dmabuf. -1 for shared memory, which the compositor copies.
    dmabuf: linux.fd_t = -1,
    pixels: []align(std.heap.page_size_min) u32,
    /// Used in place of `dmabuf` and `pixels` to draw with a shader.
    texture: ?Shader.Texture = null,
    width: u32,
    height: u32,
    stride: u32,
    /// The compositor may still read it.
    busy: bool = false,
    /// Which of its screen's pictures it has, counting from 1.
    picture: u64 = 0,

    /// Around writing to the pixels: waits for the GPU to finish reading, and shows it the result.
    fn sync(buffer: Buffer, edge: enum(u64) { start = 0, end = 1 << 2 }) void {
        if (buffer.dmabuf < 0) return;
        const write = 2;
        const flags: u64 = write | @backingInt(edge);
        while (linux.errno(linux.ioctl(buffer.dmabuf, linux.IOCTL.IOW('b', 0, u64), @intFromPtr(&flags))) == .INTR) {}
    }
};

const Screen = struct {
    /// Its wl_registry name, and its wl_output.
    global: u32,
    output: u32,
    surface: u32 = 0,
    viewport: u32 = 0,
    layer_surface: u32 = 0,

    /// In real pixels, before `rotated`.
    mode: [2]u32 = .{ 0, 0 },
    rotated: bool = false,
    /// In the compositor's scaled units. 0 until it has placed the surface.
    size: [2]u32 = .{ 0, 0 },

    /// Two, for drawing one frame while the last is on screen. A still wallpaper needs only one.
    buffers: [2]?Buffer = .{ null, null },
    flowers: Flowers = .{},
    needs_draw: bool = false,
    /// How many pictures were drawn at this size, and which buffer has the last.
    pictures: u64 = 0,
    last: u1 = 0,
    /// Where the mouse is over it, in the scaled units, and where it was in the last picture.
    pointer: ?[2]f32 = null,
    drawn_pointer: ?[2]f32 = null,
    /// When to draw again, if the drawing moves.
    due: ?f64 = null,
    /// The wl_callback for the last picture having been shown. Nothing new is drawn before that,
    /// so a screen that is off costs nothing.
    frame: u32 = 0,
    /// Its first picture has been shown.
    shown: bool = false,

    fn movePointer(screen: *Screen, to: ?[2]f32) void {
        screen.pointer = to;
        // One that stands still gets to look at it.
        if (screen.due == null) screen.due = now();
    }
};

const Globals = struct {
    wl_compositor: u32 = 0,
    wl_shm: u32 = 0,
    wp_viewporter: u32 = 0,
    zwlr_layer_shell_v1: u32 = 0,

    /// What this program uses of each.
    const versions = .{ .wl_compositor = 4, .wl_shm = 1, .wp_viewporter = 1, .zwlr_layer_shell_v1 = 1 };
};

/// For --stats: what the last second cost.
const Stats = struct {
    since: f64,
    cpu: f64,
    drawing: f64 = 0,
    pictures: f64 = 0,

    fn start() Stats {
        return .{ .since = now(), .cpu = seconds(.PROCESS_CPUTIME_ID) };
    }

    fn add(stats: *Stats, drawing: f64) void {
        stats.drawing += drawing;
        stats.pictures += 1;
        const elapsed = now() - stats.since;
        if (elapsed < 1) return;
        const cpu = seconds(.PROCESS_CPUTIME_ID) - stats.cpu;
        std.debug.print("{d:.0} pictures/s, {d:.2} ms each, {d:.1}% of a CPU core\n", .{
            stats.pictures / elapsed, stats.drawing / stats.pictures * 1000, cpu / elapsed * 100,
        });
        stats.* = start();
    }
};

const App = struct {
    client: wayland.Client,
    /// Every global has been announced.
    ready: bool = false,
    globals: Globals = .{},
    /// With both, a moving picture is in memory the GPU reads directly, instead of the compositor
    /// copying all of it every time. Optional: /dev/udmabuf is usually for the `kvm` group only.
    dmabuf: u32 = 0,
    udmabuf: linux.fd_t,
    /// Until the compositor has said which GPU it uses.
    shader: ?Shader = null,
    feedback: u32 = 0,
    /// The compositor's memory formats, and its GPU, until then.
    formats: linux.fd_t = -1,
    formats_size: u32 = 0,
    device: u64 = 0,
    seat: u32 = 0,
    pointer: u32 = 0,
    /// Optional: gives the mouse its usual look over the wallpaper.
    cursor_shapes: u32 = 0,
    cursor_shape: u32 = 0,
    screens: std.ArrayList(Screen) = .empty,
    started: f64,
    args: Args,
    options: Options,
    stats: ?Stats,
    instance: Instance,
    /// What to draw. Null once every screen shows it, as it can be large. Read again for a new screen.
    wall: ?Wall,
    wall_memory: std.heap.ArenaAllocator,
    hash: u64,
    image_hash: u64,
    /// Instead of by Flowers.zig or from an image.
    draws_shader: bool,
    draws_image: bool,
    /// Has shown its first picture everywhere, and is the only one running.
    settled: bool = false,
    /// With --live: changes to the files it came from, and the signal to become still.
    changes: linux.fd_t = -1,
    signals: linux.fd_t = -1,
    /// With --live and a shader: where edits come in.
    edits: linux.fd_t = -1,
    /// With --wait: closed to tell the process that waits that it can return. See waitForPicture.
    waiting: linux.fd_t = -1,
    /// The one started to show a change, which ends this one unless it fails.
    successor: linux.pid_t = 0,

    fn moves(app: *const App) bool {
        return app.draws_shader and app.args.live;
    }

    fn getWall(app: *App) !Wall {
        if (app.wall == null) app.wall = try app.args.load(app.wall_memory.allocator(), app.instance, app.options.seed);
        return app.wall.?;
    }

    /// Once every screen shows its first picture.
    fn settle(app: *App) !void {
        for (app.screens.items) |screen| if (!screen.shown) return;
        if (app.screens.items.len == 0) return;
        if (!app.settled) {
            app.settled = true;
            if (app.args.live) try app.listen();
            try app.instance.takeOver(app.args.live);
            // Only now, as the old one may have been watching it.
            if (app.args.chosen and !app.args.isCurrent(app.instance)) {
                const arena = app.wall_memory.allocator();
                try std.Io.Dir.cwd().createDirPath(app.instance.io, app.instance.folder);
                try (try app.getWall()).write(arena, app.instance.io, app.instance.current);
            }
            if (app.waiting >= 0) {
                // Its file is only for handing over what to draw. From here on that's current.wall.
                app.args = .{
                    .all = if (app.args.live) &[_:null]?[*:0]const u8{ "md-wallpaper", "--live" } else &[_:null]?[*:0]const u8{"md-wallpaper"},
                    .live = app.args.live,
                };
                detach(app.waiting);
                app.waiting = -1;
            }
            if (app.args.live) try app.watch();
            if (app.moves()) app.edits = Edit.listen(app.instance.socket) catch |err| edits: {
                std.log.warn("can't take edits: {t}", .{err});
                break :edits -1;
            };
            priority.drop();
        }
        app.wall = null;
        _ = app.wall_memory.reset(.free_all);
    }

    /// For the signal to become still, which ends a program that isn't ready for it.
    fn listen(app: *App) !void {
        var usr1 = linux.sigemptyset();
        linux.sigaddset(&usr1, .USR1);
        _ = linux.sigprocmask(linux.SIG.BLOCK, &usr1, null);
        const signals = linux.signalfd(-1, &usr1, linux.SFD.CLOEXEC | linux.SFD.NONBLOCK);
        if (linux.errno(signals) != .SUCCESS) return error.NoSignalfd;
        app.signals = @intCast(signals);
    }

    fn watch(app: *App) !void {
        const changes = linux.inotify_init1(linux.IN.CLOEXEC | linux.IN.NONBLOCK);
        if (linux.errno(changes) != .SUCCESS) return error.NoInotify;
        app.changes = @intCast(changes);
        // Their folders, as most editors replace a file instead of writing to it.
        for (app.args.sources(app.instance)) |source| {
            var buffer: [std.fs.max_path_bytes]u8 = undefined;
            const folder = try std.fmt.bufPrintSentinel(&buffer, "{s}", .{std.fs.path.dirname(source orelse continue) orelse "."}, 0);
            _ = linux.inotify_add_watch(app.changes, folder, linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO);
        }
    }

    /// Shows a change by starting over, so that one that doesn't work leaves this picture alone.
    fn readChanges(app: *App) !void {
        var buffer: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        const sources = app.args.sources(app.instance);
        var changed: ?usize = null;
        while (true) {
            const len = linux.read(app.changes, &buffer, buffer.len);
            if (linux.errno(len) != .SUCCESS) break;
            var at: usize = 0;
            while (at < len) {
                const event: *const linux.inotify_event = @ptrCast(@alignCast(buffer[at..].ptr));
                at += @sizeOf(linux.inotify_event) + event.len;
                const name = event.getName() orelse continue;
                for (sources, 0..) |source, i| {
                    if (std.mem.eql(u8, std.fs.path.basename(source orelse continue), name)) changed = i;
                }
            }
        }
        const i = changed orelse return;
        // After an edit, the window writes what already shows.
        if (i == sources.len - 1 and app.isShown() catch false) return;
        // The last is current.wall, which another program wrote: no longer what the arguments say.
        app.replace(if (i == sources.len - 1) &[_:null]?[*:0]const u8{ "md-wallpaper", "--live" } else app.args.all);
    }

    /// Whether current.wall is what this one shows.
    fn isShown(app: *App) !bool {
        var memory: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer memory.deinit();
        const wall: Wall = try .read(memory.allocator(), app.instance.io, app.instance.current);
        return try wall.hash(memory.allocator()) == app.hash;
    }

    /// Goes on with another shader, without starting over. One that is wrong changes nothing.
    fn takeEdit(app: *App) !void {
        var memory: std.heap.ArenaAllocator = .init(alloc);
        defer memory.deinit();
        const arena = memory.allocator();
        const edit: Edit = Edit.receive(arena, app.edits) catch return orelse return;
        defer _ = linux.close(edit.from);
        const wanted = edit.wanted;
        const source = (Wall{ .options = wanted.options, .shader = wanted.shader }).source();
        // Without a hole, the surface was made to let the mouse through.
        if (source == null or app.shader == null or (wanted.options.hole == 0) != (app.options.hole == 0)) return edit.reply(.start_over, "");
        app.shader.?.use(arena, source.?) catch |err| {
            const problem = Shader.problem();
            return edit.reply(.wrong, if (problem.len > 0) problem else @errorName(err));
        };
        app.options = wanted.options;
        app.hash = try Wall.hashWith(arena, wanted.options, source.?, app.image_hash);
        for (app.screens.items) |*screen| {
            // From frame 0, as the last picture may mean nothing to it.
            screen.pictures = 0;
            for (&screen.buffers) |*slot| if (slot.*) |*buffer| {
                buffer.picture = 0;
            };
            screen.needs_draw = true;
        }
        edit.reply(.shown, "");
    }

    /// Starts a still one, with the picture that is on the screen now.
    fn freeze(app: *App) !void {
        var info: linux.signalfd_siginfo = undefined;
        if (linux.errno(linux.read(app.signals, @ptrCast(&info), @sizeOf(linux.signalfd_siginfo))) != .SUCCESS) return;
        if (app.draws_shader) for (app.screens.items) |screen| {
            const last = screen.buffers[screen.last] orelse continue;
            const pixels = try alloc.alloc(u32, last.width * last.height);
            defer alloc.free(pixels);
            Shader.copy(last.texture orelse continue, pixels, last.width, last.width, last.height);
            try app.instance.writeStill(app.hash, pixels, last.width, last.width, last.height);
        };
        // With the file, or it would ask this one again.
        app.replace(&[_:null]?[*:0]const u8{ "md-wallpaper", app.instance.current });
    }

    fn replace(app: *App, args: [*:null]const ?[*:0]const u8) void {
        app.reap();
        // Still busy with an older change.
        if (app.successor != 0) {
            _ = linux.kill(app.successor, .KILL);
            var status: i32 = undefined;
            _ = linux.waitpid(app.successor, &status, 0);
        }
        app.successor = app.instance.start(args);
    }

    fn reap(app: *App) void {
        var status: i32 = undefined;
        if (app.successor != 0 and linux.waitpid(app.successor, &status, linux.W.NOHANG) == @as(usize, @intCast(app.successor))) app.successor = 0;
    }

    /// Draws a shader's still picture in a child process, whose memory for the graphics driver goes with it.
    fn drawStill(app: *App, buffer: Buffer) !void {
        if (app.instance.readStill(app.hash, buffer.pixels, buffer.stride, buffer.width, buffer.height)) return;
        const wall = try app.getWall();
        const child = linux.fork();
        if (linux.errno(child) != .SUCCESS) return error.OutOfMemory;
        if (child == 0) {
            app.drawStillHere(wall, buffer) catch |err| {
                std.log.err("can't draw the shader: {t}", .{err});
                linux.exit_group(1);
            };
            linux.exit_group(0);
        }
        var status: i32 = undefined;
        while (linux.errno(linux.waitpid(@intCast(child), &status, 0)) == .INTR) {}
        if (status != 0) return error.ShaderFailed;
    }

    fn drawStillHere(app: *App, wall: Wall, buffer: Buffer) !void {
        const shader: Shader = try .init(app.wall_memory.allocator(), wall.source().?, wall.image, try openGpu(app.device), &.{}, true);
        try shader.drawStill(buffer.pixels, buffer.stride, buffer.width, buffer.height, app.options);
        app.instance.writeStill(app.hash, buffer.pixels, buffer.stride, buffer.width, buffer.height) catch |err| {
            std.log.warn("can't save the picture for next time: {t}", .{err});
        };
    }

    fn handle(app: *App, message: wire.Message) !void {
        const object = message.header.object_id;
        const opcode = message.header.opcode;
        var args: wire.Reader = try .init(message.bytes);

        if (object == wayland.Client.registry) switch (opcode) {
            wire.wl_registry.ev_global => {
                const name = try args.readU32();
                const interface = try args.readString() orelse return error.MalformedMessage;
                try app.addGlobal(name, interface, try args.readU32());
            },
            wire.wl_registry.ev_global_remove => {
                const name = try args.readU32();
                for (app.screens.items, 0..) |screen, i| {
                    if (screen.global == name) return app.removeScreen(i);
                }
            },
            else => {},
        } else if (object == wayland.Client.announced) {
            inline for (@typeInfo(Globals).@"struct".field_names) |name| {
                if (@field(app.globals, name) == 0) {
                    std.log.err("the compositor has no {s}", .{name});
                    return error.Unsupported;
                }
            }
            if (app.draws_shader and app.dmabuf == 0) {
                std.log.err("the compositor has no zwp_linux_dmabuf_v1 version 4, which life and --shader need", .{});
                return error.Unsupported;
            }
            app.ready = true;
            for (app.screens.items) |*screen| try app.addSurface(screen);
        } else if (app.feedback != 0 and object == app.feedback) {
            try app.feedbackEvent(opcode, &args);
        } else if (object == app.seat) {
            if (opcode != wire.wl_seat.ev_capabilities or app.pointer != 0) return;
            if (try args.readU32() & wire.wl_seat.capability_pointer == 0) return;
            app.pointer = app.client.newId();
            try app.client.send(app.seat, wire.wl_seat.req_get_pointer, &.{app.pointer});
            if (app.cursor_shapes == 0) return;
            app.cursor_shape = app.client.newId();
            try app.client.send(app.cursor_shapes, wire.wp_cursor_shape_manager_v1.req_get_pointer, &.{ app.cursor_shape, app.pointer });
        } else if (object == app.pointer) {
            try app.pointerEvent(opcode, &args);
        } else for (app.screens.items, 0..) |*screen, i| {
            if (object == screen.output) return outputEvent(screen, opcode, &args);
            if (object == screen.layer_surface) switch (opcode) {
                wire.zwlr_layer_surface_v1.ev_configure => {
                    try app.client.send(object, wire.zwlr_layer_surface_v1.req_ack_configure, &.{try args.readU32()});
                    screen.size = .{ try args.readU32(), try args.readU32() };
                    screen.needs_draw = true;
                    return;
                },
                wire.zwlr_layer_surface_v1.ev_closed => return app.removeScreen(i),
                else => return,
            };
            if (object == screen.frame) {
                screen.frame = 0;
                screen.shown = true;
                return;
            }
            for (&screen.buffers) |*slot| if (slot.*) |*buffer| {
                if (object == buffer.params) {
                    if (opcode == wire.zwp_linux_buffer_params_v1.ev_created) {
                        buffer.id = try args.readU32();
                        try app.client.send(object, wire.zwp_linux_buffer_params_v1.req_destroy, &.{});
                        buffer.params = 0;
                    } else if (buffer.texture != null) {
                        return error.CompositorRefusedMemory;
                    } else {
                        // The GPU can't read it. Go on with shared memory.
                        app.dmabuf = 0;
                        try app.freeBuffer(slot);
                    }
                    return;
                }
                if (object != buffer.id) continue;
                buffer.busy = false;
                if (screen.due == null) try app.freeBuffer(slot);
                return;
            };
        }
    }

    fn pointerEvent(app: *App, opcode: u16, args: *wire.Reader) !void {
        // Not every shader looks at it.
        const used = !app.draws_shader or (if (app.shader) |shader| shader.pointer >= 0 else false);
        switch (opcode) {
            wire.wl_pointer.ev_enter => {
                const serial = try args.readU32();
                const surface = try args.readU32();
                const at: [2]f32 = .{ try args.readFixed(), try args.readFixed() };
                for (app.screens.items) |*screen| {
                    if (used and screen.surface == surface) screen.movePointer(at);
                }
                const shape = wire.wp_cursor_shape_device_v1;
                if (app.cursor_shape != 0) try app.client.send(app.cursor_shape, shape.req_set_shape, &.{ serial, shape.shape_default });
            },
            wire.wl_pointer.ev_motion => {
                _ = try args.readU32();
                const at: [2]f32 = .{ try args.readFixed(), try args.readFixed() };
                // It is over the one it entered last.
                for (app.screens.items) |*screen| {
                    if (screen.pointer != null) screen.movePointer(at);
                }
            },
            wire.wl_pointer.ev_leave => for (app.screens.items) |*screen| {
                if (screen.pointer != null) screen.movePointer(null);
            },
            else => {},
        }
    }

    fn addGlobal(app: *App, name: u32, interface: []const u8, version: u32) !void {
        if (app.options.hole > 0 and app.seat == 0 and std.mem.eql(u8, interface, "wl_seat")) {
            app.seat = try app.client.bind(name, interface, 1);
            return;
        }
        if (std.mem.eql(u8, interface, "wp_cursor_shape_manager_v1")) {
            app.cursor_shapes = try app.client.bind(name, interface, 1);
            return;
        }
        if (std.mem.eql(u8, interface, "wl_output")) {
            if (version < 3) return error.OldCompositor;
            try app.screens.append(alloc, .{ .global = name, .output = try app.client.bind(name, interface, 3) });
            if (app.ready) try app.addSurface(&app.screens.items[app.screens.items.len - 1]);
            return;
        }
        if (app.draws_shader and std.mem.eql(u8, interface, "zwp_linux_dmabuf_v1")) {
            if (version < 4) return;
            app.dmabuf = try app.client.bind(name, interface, 4);
            app.feedback = app.client.newId();
            return app.client.send(app.dmabuf, wire.zwp_linux_dmabuf_v1.req_get_default_feedback, &.{app.feedback});
        }
        if (std.mem.eql(u8, interface, "zwp_linux_dmabuf_v1") and version >= 3 and app.udmabuf >= 0) {
            app.dmabuf = try app.client.bind(name, interface, 3);
            return;
        }
        inline for (@typeInfo(Globals).@"struct".field_names) |wanted| {
            if (std.mem.eql(u8, interface, wanted)) {
                const needed = @field(Globals.versions, wanted);
                if (version < needed) return error.OldCompositor;
                @field(app.globals, wanted) = try app.client.bind(name, interface, needed);
            }
        }
    }

    /// zwp_linux_dmabuf_feedback_v1: which GPU to use, and which formats.
    fn feedbackEvent(app: *App, opcode: u16, args: *wire.Reader) !void {
        switch (opcode) {
            wire.zwp_linux_dmabuf_feedback_v1.ev_done => {
                // Sent again when something changes, which a restart picks up.
                if (app.shader == null and app.args.live) app.shader = try app.loadShader();
            },
            wire.zwp_linux_dmabuf_feedback_v1.ev_format_table => {
                if (app.formats >= 0) _ = linux.close(app.formats);
                app.formats = try app.client.takeFd();
                app.formats_size = try args.readU32();
            },
            wire.zwp_linux_dmabuf_feedback_v1.ev_main_device => app.device = std.mem.bytesToValue(u64, try args.readArray()),
            else => {},
        }
    }

    fn loadShader(app: *App) !Shader {
        var arena: std.heap.ArenaAllocator = .init(alloc);
        const wall = try app.getWall();
        const Format = extern struct { format: u32, _: u32, modifier: u64 };
        const table = try std.posix.mmap(null, app.formats_size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, app.formats, 0);
        defer std.posix.munmap(table);
        var modifiers: std.ArrayList(u64) = .empty;
        var implicit = false;
        for (std.mem.bytesAsSlice(Format, table)) |entry| {
            if (entry.format != Shader.format) continue;
            if (entry.modifier == Shader.implicit_modifier) implicit = true else try modifiers.append(arena.allocator(), entry.modifier);
        }
        return .init(app.wall_memory.allocator(), wall.source().?, wall.image, try openGpu(app.device), modifiers.items, implicit);
    }

    fn outputEvent(screen: *Screen, opcode: u16, args: *wire.Reader) !void {
        switch (opcode) {
            wire.wl_output.ev_geometry => {
                for (0..5) |_| _ = try args.readU32();
                for (0..2) |_| _ = try args.readString();
                // Odd transforms turn the screen by 90 or 270 degrees.
                screen.rotated = try args.readU32() % 2 == 1;
            },
            wire.wl_output.ev_mode => {
                if (try args.readU32() & wire.wl_output.mode_current == 0) return;
                screen.mode = .{ try args.readU32(), try args.readU32() };
            },
            wire.wl_output.ev_done => screen.needs_draw = true,
            else => {},
        }
    }

    /// A surface over the whole screen, behind everything, that takes no input but the mouse for a hole.
    fn addSurface(app: *App, screen: *Screen) !void {
        const layer = wire.zwlr_layer_surface_v1;
        screen.surface = app.client.newId();
        try app.client.send(app.globals.wl_compositor, wire.wl_compositor.req_create_surface, &.{screen.surface});
        screen.viewport = app.client.newId();
        try app.client.send(app.globals.wp_viewporter, wire.wp_viewporter.req_get_viewport, &.{ screen.viewport, screen.surface });

        screen.layer_surface = app.client.newId();
        const out = &app.client.out.buf;
        const start = try wire.beginMessage(out, alloc, app.globals.zwlr_layer_shell_v1, wire.zwlr_layer_shell_v1.req_get_layer_surface);
        for ([_]u32{ screen.layer_surface, screen.surface, screen.output, @backingInt(wayland.Layer.background) }) |arg| {
            try wire.writeU32(out, alloc, arg);
        }
        try wire.writeString(out, alloc, "wallpaper");
        wire.endMessage(out, start);
        try app.client.send(screen.layer_surface, layer.req_set_anchor, &.{layer.anchor_top | layer.anchor_bottom | layer.anchor_left | layer.anchor_right});
        // Reach under panels that reserve space.
        try app.client.send(screen.layer_surface, layer.req_set_exclusive_zone, &.{@bitCast(@as(i32, -1))});

        if (app.options.hole == 0) {
            const region = app.client.newId();
            try app.client.send(app.globals.wl_compositor, wire.wl_compositor.req_create_region, &.{region});
            try app.client.send(screen.surface, wire.wl_surface.req_set_input_region, &.{region});
            try app.client.send(region, wire.wl_region.req_destroy, &.{});
        }
        // Without a buffer: asks for the size.
        try app.client.send(screen.surface, wire.wl_surface.req_commit, &.{});
    }

    fn removeScreen(app: *App, index: usize) !void {
        var screen = app.screens.swapRemove(index);
        if (screen.surface != 0) {
            try app.client.send(screen.viewport, wire.wp_viewport.req_destroy, &.{});
            try app.client.send(screen.layer_surface, wire.zwlr_layer_surface_v1.req_destroy, &.{});
            try app.client.send(screen.surface, wire.wl_surface.req_destroy, &.{});
        }
        for (&screen.buffers) |*slot| try app.freeBuffer(slot);
        screen.flowers.deinit();
        try app.client.send(screen.output, wire.wl_output.req_release, &.{});
    }

    fn drawScreen(app: *App, screen: *Screen) !void {
        // The compositor hasn't said yet which GPU it uses.
        if (app.draws_shader and (if (app.args.live) app.shader == null else app.device == 0)) return;
        if (screen.due) |due| {
            if (screen.frame == 0 and now() >= due) screen.needs_draw = true;
        }
        if (!screen.needs_draw or screen.size[0] == 0 or screen.size[1] == 0 or screen.mode[0] == 0) return;
        // An image keeps its own size, and the compositor scales it.
        const image: ?Picture = if (app.draws_image) (try app.getWall()).image else null;
        const width, const height = if (image) |i| .{ i.width, i.height } else if (screen.rotated) .{ screen.mode[1], screen.mode[0] } else screen.mode;

        // Both are busy only until the compositor releases one, which gets here again.
        const index: u1, const slot = for (&screen.buffers, 0..) |*slot, i| {
            // A shader may read the last picture.
            if (app.moves() and screen.pictures > 0 and i == screen.last) continue;
            if (slot.* == null or !slot.*.?.busy) break .{ @intCast(i), slot };
        } else return;
        // The compositor keeps reading a dmabuf, but is done with shared memory once it has a copy.
        // So a still picture is better off in shared memory, and so is the first, which may be one.
        const direct = screen.due != null and app.dmabuf != 0;
        if (slot.*) |buffer| {
            if (buffer.width != width or buffer.height != height or (buffer.texture == null and (buffer.dmabuf >= 0) != direct)) try app.freeBuffer(slot);
        }
        if (slot.* == null) slot.* = if (app.moves()) try app.newTexture(width, height) else try app.newBuffer(width, height, direct);
        const buffer = &slot.*.?;
        // Its answer gets here again.
        if (buffer.id == 0) return;

        const start = now();
        const last = screen.buffers[screen.last];
        if (last == null or last.?.width != width or last.?.height != height) {
            screen.pictures = 0;
            for (&screen.buffers) |*other| if (other.*) |*b| {
                b.picture = 0;
            };
        }
        const pointer: ?[2]f32 = if (screen.pointer) |at| .{
            at[0] * @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(screen.size[0])),
            at[1] * @as(f32, @floatFromInt(height)) / @as(f32, @floatFromInt(screen.size[1])),
        } else null;
        var changed: [4]u32 = .{ 0, 0, width, height };
        const next: Canvas.Next = if (image) |picture| next: {
            for (0..height) |y| {
                for (buffer.pixels[y * buffer.stride ..][0..width], 0..) |*pixel, x| {
                    pixel.* = std.mem.readInt(u24, picture.rgb[(y * width + x) * 3 ..][0..3], .big);
                }
            }
            try app.crop(screen.*, width, height);
            break :next .still;
        } else if (app.draws_shader and !app.args.live) next: {
            try app.drawStill(buffer.*);
            break :next .still;
        } else if (app.shader) |shader| next: {
            shader.draw(buffer.texture.?, if (screen.pictures > 0) last.?.texture else null, .{
                .width = width,
                .height = height,
                .frame = @truncate(screen.pictures),
                .seconds = start - app.started,
                .pointer = pointer,
                .hole = app.options.hole,
            });
            const fps: f64 = @floatFromInt(app.options.fps);
            const moved = shader.pointer >= 0 and !std.meta.eql(screen.pointer, screen.drawn_pointer);
            break :next if (!shader.moves and !moved) .still else .{ .after = if (fps == 0) 0 else 1 / fps };
        } else next: {
            buffer.sync(.start);
            defer buffer.sync(.end);
            break :next try screen.flowers.draw(app.options, .{
                .pixels = buffer.pixels,
                .width = width,
                .height = height,
                .stride = buffer.stride,
                .seconds = start - app.started,
                .pointer = pointer,
                .age = if (buffer.picture == 0) 0 else screen.pictures + 1 - buffer.picture,
                .changed = &changed,
            });
        };
        screen.drawn_pointer = screen.pointer;
        screen.pictures += 1;
        screen.last = index;
        buffer.picture = screen.pictures;
        if (app.stats) |*stats| stats.add(now() - start);
        screen.needs_draw = false;
        screen.due = switch (next) {
            .still => null,
            .after => |wait| start + wait,
        };
        screen.frame = 0;
        buffer.busy = true;

        const surface = wire.wl_surface;
        try app.client.send(screen.viewport, wire.wp_viewport.req_set_destination, &screen.size);
        if (buffer.texture != null) {
            // OpenGL's first row is the lowest.
            try app.client.send(screen.surface, surface.req_set_buffer_transform, &.{wire.wl_output.transform_flipped_180});
        }
        try app.client.send(screen.surface, surface.req_attach, &.{ buffer.id, 0, 0 });
        try app.client.send(screen.surface, surface.req_damage_buffer, &.{ changed[0], changed[1], changed[2] - changed[0], changed[3] - changed[1] });
        if (screen.due != null or !screen.shown) {
            screen.frame = app.client.newId();
            try app.client.send(screen.surface, surface.req_frame, &.{screen.frame});
        }
        try app.client.send(screen.surface, surface.req_commit, &.{});
        // A still picture needs only its own memory.
        const other = &screen.buffers[1 - index];
        if (screen.due == null) if (other.*) |b| if (!b.busy) try app.freeBuffer(other);
    }

    /// Shows the middle of an image, as much as fits the shape of the screen.
    fn crop(app: *App, screen: Screen, width: u32, height: u32) !void {
        const set_source = 1; // wp_viewport's: x, y, width and height, in 256ths of a pixel
        const w: f64 = @floatFromInt(width);
        const h: f64 = @floatFromInt(height);
        const across: f64 = @floatFromInt(screen.size[0]);
        const down: f64 = @floatFromInt(screen.size[1]);
        const scale = @max(across / w, down / h);
        const part = [2]f64{ @min(w, across / scale), @min(h, down / scale) };
        const source = [4]u32{
            @intFromFloat((w - part[0]) / 2 * 256),
            @intFromFloat((h - part[1]) / 2 * 256),
            // Not 0, for an image of a pixel or so.
            @max(1, @as(u32, @intFromFloat(part[0] * 256))),
            @max(1, @as(u32, @intFromFloat(part[1] * 256))),
        };
        try app.client.send(screen.viewport, set_source, &source);
    }

    fn newBuffer(app: *App, width: u32, height: u32, direct: bool) !Buffer {
        // GPUs want rows to start at multiples of 256 bytes.
        const stride = std.mem.alignForward(u32, width, 64);
        const bytes = std.mem.alignForward(u64, @as(u64, stride) * height * 4, std.heap.page_size_min);
        const size = std.math.cast(u31, bytes) orelse return error.ScreenTooLarge;
        const memory = try std.posix.memfd_create("md-wallpaper", linux.MFD.CLOEXEC | linux.MFD.ALLOW_SEALING);
        defer _ = linux.close(memory);
        if (linux.errno(linux.ftruncate(memory, size)) != .SUCCESS) return error.OutOfMemory;
        // POPULATE: one call instead of a page fault every 1024 pixels.
        const map = try std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .POPULATE = true }, memory, 0);
        errdefer std.posix.munmap(map);
        var buffer: Buffer = .{ .pixels = @ptrCast(map), .width = width, .height = height, .stride = stride };

        if (direct) {
            if (app.makeDmabuf(memory, size)) |fd| {
                buffer.dmabuf = fd;
                // Modifier 0: rows of pixels, not tiles.
                buffer.params = try app.shareDmabuf(&.{fd}, &.{0}, &.{stride * 4}, width, height, 0);
                return buffer;
            }
            app.dmabuf = 0;
        }
        const pool = app.client.newId();
        buffer.id = app.client.newId();
        try app.client.sendFd(memory);
        try app.client.send(app.globals.wl_shm, wire.wl_shm.req_create_pool, &.{ pool, size });
        try app.client.send(pool, wire.wl_shm_pool.req_create_buffer, &.{ buffer.id, 0, width, height, stride * 4, wire.wl_shm.format_xrgb8888 });
        try app.client.send(pool, wire.wl_shm_pool.req_destroy, &.{});
        return buffer;
    }

    fn newTexture(app: *App, width: u32, height: u32) !Buffer {
        const texture = try app.shader.?.newTexture(width, height);
        const n = texture.planes;
        return .{
            .params = try app.shareDmabuf(texture.fds[0..n], texture.offsets[0..n], texture.strides[0..n], width, height, texture.modifier),
            .pixels = &.{},
            .texture = texture,
            .width = width,
            .height = height,
            .stride = 0,
        };
    }

    /// Asks the compositor to accept it, and returns the request.
    fn shareDmabuf(app: *App, fds: []const linux.fd_t, offsets: []const u32, strides: []const u32, width: u32, height: u32, modifier: u64) !u32 {
        const params = wire.zwp_linux_buffer_params_v1;
        const xrgb8888 = std.mem.readInt(u32, "XR24", .little);
        const id = app.client.newId();
        try app.client.send(app.dmabuf, wire.zwp_linux_dmabuf_v1.req_create_params, &.{id});
        for (fds, offsets, strides, 0..) |fd, offset, stride, plane| {
            try app.client.sendFd(fd);
            try app.client.send(id, params.req_add, &.{ @intCast(plane), offset, stride, @truncate(modifier >> 32), @truncate(modifier) });
        }
        try app.client.send(id, params.req_create, &.{ width, height, xrgb8888, 0 });
        return id;
    }

    /// The same memory as a dmabuf, or null if the kernel won't.
    fn makeDmabuf(app: *App, memory: linux.fd_t, size: u64) ?linux.fd_t {
        // struct udmabuf_create
        const Create = extern struct { memfd: u32, flags: u32, offset: u64, size: u64 };
        const cloexec = 1;
        // Required: memory the GPU reads may not go away.
        if (linux.errno(linux.fcntl(memory, linux.F.ADD_SEALS, linux.F.SEAL_SHRINK)) != .SUCCESS) return null;
        const create: Create = .{ .memfd = @intCast(memory), .flags = cloexec, .offset = 0, .size = size };
        const rc = linux.ioctl(app.udmabuf, linux.IOCTL.IOW('u', 0x42, Create), @intFromPtr(&create));
        return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else null;
    }

    fn freeBuffer(app: *App, slot: *?Buffer) !void {
        const buffer = slot.* orelse return;
        if (buffer.id != 0) try app.client.send(buffer.id, wire.wl_buffer.req_destroy, &.{});
        if (buffer.params != 0) try app.client.send(buffer.params, wire.zwp_linux_buffer_params_v1.req_destroy, &.{});
        if (buffer.dmabuf >= 0) _ = linux.close(buffer.dmabuf);
        if (buffer.texture) |texture| texture.deinit() else std.posix.munmap(@ptrCast(buffer.pixels));
        slot.* = null;
    }

    /// Milliseconds until a picture is due. -1 when only the compositor has something to say.
    fn timeout(app: *const App) i32 {
        var wait: ?f64 = null;
        for (app.screens.items) |screen| {
            // One that is due and still not drawn waits for the compositor to release a buffer.
            if (screen.frame != 0 or screen.needs_draw) continue;
            const left = @max(0, (screen.due orelse continue) - now());
            wait = @min(wait orelse left, left);
        }
        return @intFromFloat(@min(@ceil((wait orelse return -1) * 1000), std.math.maxInt(i32)));
    }

    fn run(app: *App) !noreturn {
        while (true) {
            // The last three are only there with --live. It skips descriptors of -1.
            var poll = [_]linux.pollfd{
                .{ .fd = app.client.fd, .events = app.client.flush(), .revents = 0 },
                .{ .fd = app.changes, .events = linux.POLL.IN, .revents = 0 },
                .{ .fd = app.signals, .events = linux.POLL.IN, .revents = 0 },
                .{ .fd = app.edits, .events = linux.POLL.IN, .revents = 0 },
            };
            _ = linux.poll(&poll, poll.len, app.timeout());
            if (poll[1].revents != 0) try app.readChanges();
            if (poll[2].revents != 0) try app.freeze();
            if (poll[3].revents != 0) try app.takeEdit();
            try app.client.receive();
            while (try app.client.next()) |message| try app.handle(message);
            for (app.screens.items) |*screen| try app.drawScreen(screen);
            if (app.wall != null or !app.settled) try app.settle();
        }
    }
};

/// The GPU with this device number, which may be of either of its two nodes. Everyone may draw with
/// the render node. The card node also controls the screens, so only for a GPU without the other.
fn openGpu(device: u64) !linux.fd_t {
    // As the kernel's new_encode_dev and glibc's makedev have it.
    const major = (device >> 8 & 0xfff) | (device >> 32 & 0xfffff000);
    const minor = (device & 0xff) | (device >> 12 & 0xffffff00);
    for ([_][]const u8{ "renderD", "card" }) |node| for (0..256) |n| {
        var buf: [80]u8 = undefined;
        const same = try std.fmt.bufPrintSentinel(&buf, "/sys/dev/char/{d}:{d}/device/drm/{s}{d}", .{ major, minor, node, n }, 0);
        if (linux.errno(linux.access(same, linux.F_OK)) != .SUCCESS) continue;
        const path = try std.fmt.bufPrintSentinel(&buf, "/dev/dri/{s}{d}", .{ node, n }, 0);
        const rc = linux.open(path, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) continue;
        // A card opened while the compositor is away would keep the screens from it.
        const drop_master = linux.IOCTL.IO('d', 0x1f);
        if (node[0] == 'c') _ = linux.ioctl(@intCast(rc), drop_master, 0);
        return @intCast(rc);
    };
    std.log.err("can't open the compositor's GPU, device {d}:{d}", .{ major, minor });
    return error.NoGpu;
}

fn openUdmabuf() linux.fd_t {
    const rc = linux.open("/dev/udmabuf", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
    return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else -1;
}

fn now() f64 {
    return seconds(.MONOTONIC);
}

fn seconds(clock: linux.clockid_t) f64 {
    var time: linux.timespec = undefined;
    _ = linux.clock_gettime(clock, &time);
    return @as(f64, @floatFromInt(time.sec)) + @as(f64, @floatFromInt(time.nsec)) / std.time.ns_per_s;
}

const Args = struct {
    /// All of them, for starting over.
    all: [*:null]const ?[*:0]const u8,
    /// A `.wall` file.
    file: ?[:0]const u8 = null,
    /// A GLSL ES fragment shader to draw with. See Shader.zig.
    shader: ?[:0]const u8 = null,
    /// A PPM file.
    image: ?[:0]const u8 = null,
    /// Where to write it as a `.wall` file, instead of showing it.
    save: ?[:0]const u8 = null,
    live: bool = false,
    stats: bool = false,
    /// Return once it shows, or with what went wrong. For programs that start it.
    wait: bool = false,
    /// Give the live one this to go on with, as in Edit.zig.
    edit: ?[:0]const u8 = null,
    /// Instead of showing one: end the one that runs, print which runs, or open the window to choose one.
    stop: bool = false,
    status: bool = false,
    window: bool = false,
    /// Draw pictures for the window, as Preview.zig says, instead of a wallpaper.
    preview: bool = false,
    /// Says what to draw. Otherwise that's current.wall.
    chosen: bool = false,

    /// Changes `options`, and returns the rest.
    fn parse(all: []const [*:0]const u8, options: *Options) !Args {
        var args: Args = .{ .all = @ptrCast(all.ptr) };
        var i: usize = 1;
        next: while (i < all.len) : (i += 1) {
            const arg = std.mem.span(all[i]);
            inline for (.{ "live", "stats", "wait", "stop", "status", "window", "preview" }) |name| if (std.mem.eql(u8, arg, "--" ++ name)) {
                @field(args, name) = true;
                continue :next;
            };
            // Alone, --save is for the current one.
            if (!std.mem.eql(u8, arg, "--save")) args.chosen = true;
            if (!std.mem.startsWith(u8, arg, "-")) {
                if (args.file != null) return error.Usage;
                args.file = arg;
                continue;
            }
            i += 1;
            if (i == all.len) return error.Usage;
            const value = std.mem.span(all[i]);
            inline for (.{ "shader", "image", "save", "edit" }) |name| if (std.mem.eql(u8, arg, "--" ++ name)) {
                @field(args, name) = value;
                continue :next;
            };
            inline for (@typeInfo(Options).@"struct".field_names) |name| if (std.mem.eql(u8, arg, "--" ++ name)) {
                const T = @FieldType(Options, name);
                @field(options, name) = switch (@typeInfo(T)) {
                    .@"enum" => std.meta.stringToEnum(T, value) orelse return error.Usage,
                    else => try std.fmt.parseInt(T, value, 10),
                };
                continue :next;
            };
            return error.Usage;
        }
        return args;
    }

    /// What they say to draw. `seed` is for a garden without one, so that it can be grown again.
    fn load(args: Args, arena: std.mem.Allocator, instance: Instance, seed: u32) !Wall {
        const cwd = std.Io.Dir.cwd();
        var wall: Wall = if (args.file) |path|
            try .read(arena, instance.io, path)
        else if (args.chosen)
            .{}
        else
            Wall.read(arena, instance.io, instance.current) catch |err| if (err == error.FileNotFound) .{} else return err;
        // Those on the command line count more than the file's.
        const count = std.mem.span(args.all).len;
        _ = try parse(@as([*]const [*:0]const u8, @ptrCast(args.all))[0..count], &wall.options);
        if (args.shader) |path| wall.shader = try cwd.readFileAllocOptions(instance.io, path, arena, .limited(16 << 20), .of(u8), 0);
        if (args.image) |path| wall.image = try .parse(try cwd.readFileAlloc(instance.io, path, arena, .limited(512 << 20)));
        if (wall.options.seed == 0) wall.options.seed = seed;
        return wall;
    }

    fn isCurrent(args: Args, instance: Instance) bool {
        return if (args.file) |path| std.mem.eql(u8, path, instance.current) else false;
    }

    /// The files it is drawn from, and current.wall.
    fn sources(args: Args, instance: Instance) [4]?[:0]const u8 {
        return .{ args.file, args.shader, args.image, instance.current };
    }
};

fn usage() u8 {
    std.debug.print("Usage: md-wallpaper --window | --stop | --status | --edit JSON | --preview | [FILE.wall] [--live] [--wait] [--stats] [--shader FILE.frag] [--image FILE.ppm] [--save FILE.wall]", .{});
    inline for (@typeInfo(Options).@"struct".field_names) |name| {
        const T = @FieldType(Options, name);
        std.debug.print(" [--{s} ", .{name});
        if (@typeInfo(T) == .@"enum") {
            for (std.enums.values(T), 0..) |value, n| std.debug.print("{s}{t}", .{ if (n == 0) "" else "|", value });
        } else std.debug.print("N", .{});
        std.debug.print("]", .{});
    }
    std.debug.print("\n", .{});
    return 2;
}

pub fn main(init: std.process.Init.Minimal) u8 {
    var ignored: Options = .{};
    const args = Args.parse(init.args.vector, &ignored) catch return usage();
    return show(init, args) catch |err| {
        std.log.err("stopped: {t}", .{err});
        return 1;
    };
}

fn show(init: std.process.Init.Minimal, args: Args) !u8 {
    var threaded: std.Io.Threaded = .init_single_threaded;
    var paths: std.heap.ArenaAllocator = .init(alloc);
    const runtime_dir = init.environ.getPosix("XDG_RUNTIME_DIR") orelse "";
    const display = init.environ.getPosix("WAYLAND_DISPLAY") orelse "wayland-0";
    const instance: Instance = try .init(paths.allocator(), threaded.io(), init.environ, runtime_dir, display);

    if (args.window) return openWindow(paths.allocator(), instance);
    if (args.preview) return Preview.run(instance.preview);
    if (args.stop) {
        if (instance.other()) |other| _ = linux.kill(other.pid, .TERM);
        return 0;
    }
    if (args.status) {
        const status: []const u8 = if (instance.other()) |other| (if (other.live) "live\n" else "still\n") else "none\n";
        _ = linux.write(1, status.ptr, status.len);
        return 0;
    }

    if (args.edit) |wanted| return Edit.send(instance.socket, wanted);

    if (!args.chosen and !args.live and args.save == null) if (instance.other()) |other| if (other.live) {
        // It knows what is on the screen now, and starts a still one with that.
        _ = linux.kill(other.pid, .USR1);
        return 0;
    };

    var seed: u32 = 0;
    _ = linux.getrandom(@ptrCast(&seed), @sizeOf(u32), 0);
    // Pages, not a heap that keeps them: an image is large, and freed once it shows.
    var memory: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    const wall = try args.load(memory.allocator(), instance, @max(seed, 1));
    if (args.save) |path| {
        try wall.write(memory.allocator(), instance.io, path);
        return 0;
    }

    // After the arguments, whose errors belong in the foreground.
    const waiting = if (args.wait) try waitForPicture() else -1;
    priority.leaveSession();
    const client = wayland.Client.connect(alloc, runtime_dir, display) catch |err| {
        std.log.err("no Wayland compositor at {s}: {t}", .{ display, err });
        return 1;
    };
    var options = wall.options;
    // Nothing moves out of the way of the mouse in a still picture.
    if (!args.live) options.hole = 0;
    var app: App = .{
        .client = client,
        .udmabuf = openUdmabuf(),
        .started = now(),
        .args = args,
        .options = options,
        .stats = if (args.stats) .start() else null,
        .instance = instance,
        .waiting = waiting,
        .wall = wall,
        .hash = try wall.hash(memory.allocator()),
        .image_hash = wall.imageHash(),
        .draws_shader = wall.source() != null,
        .draws_image = wall.source() == null and wall.image != null,
        // Last, as it is copied.
        .wall_memory = memory,
    };
    try app.run();
}

/// Goes on in a child process, and returns there what to `detach` once the picture shows. This process
/// ends then, or when the child does.
fn waitForPicture() !linux.fd_t {
    var ends: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&ends, .{ .CLOEXEC = true })) != .SUCCESS) return error.NoPipe;
    const child = linux.fork();
    if (linux.errno(child) != .SUCCESS) return error.OutOfMemory;
    if (child == 0) {
        _ = linux.close(ends[0]);
        return ends[1];
    }
    _ = linux.close(ends[1]);
    var poll = [_]linux.pollfd{.{ .fd = ends[0], .events = linux.POLL.IN, .revents = 0 }};
    const limit = 20 * std.time.ms_per_s;
    while (true) switch (linux.errno(linux.poll(&poll, poll.len, limit))) {
        .INTR => continue,
        else => break,
    };
    var shown: [1]u8 = undefined;
    if (poll[0].revents == 0) {
        std.log.err("no picture after 20 seconds", .{});
        _ = linux.kill(@intCast(child), .KILL);
    } else if (linux.read(ends[0], &shown, 1) == 1) linux.exit_group(0);
    linux.exit_group(1);
}

/// Lets go of the program that started this one, which may read the output until its end.
fn detach(waiting: linux.fd_t) void {
    const nowhere = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
    if (linux.errno(nowhere) == .SUCCESS) {
        for (0..3) |fd| _ = linux.dup2(@intCast(nowhere), @intCast(fd));
        if (nowhere > 2) _ = linux.close(@intCast(nowhere));
    }
    _ = linux.write(waiting, "1", 1);
    _ = linux.close(waiting);
}

/// The window is a web page in window/, installed beside this program. It draws nothing itself: what is
/// chosen there is shown by starting this program.
fn openWindow(arena: std.mem.Allocator, instance: Instance) !u8 {
    const bin = std.fs.path.dirname(instance.program) orelse return error.NoProgramFolder;
    const page = try std.fs.path.resolve(arena, &.{ bin, "../share/md-wallpaper" });
    const print = std.fmt.allocPrintSentinel;
    const args = [_:null]?[*:0]const u8{
        "env",
        try print(arena, "MD_VIEWER_APP_DIR={s}", .{page}, 0),
        try print(arena, "AEROGEL={s}/aerogel-prod", .{bin}, 0),
        try print(arena, "{s}/launch.sh", .{page}, 0),
        "md-wallpaper",
    };
    _ = linux.execve("/usr/bin/env", &args, instance.environment);
    return error.NoEnv;
}
