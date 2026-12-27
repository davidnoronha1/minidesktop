//! md-wallpaper: gives Flowers.zig the pixels of every screen, on the layer behind all windows.
//!
//! Talks to the compositor directly, with md-layer-proxy's Wayland code, and hands it the memory
//! Flowers.zig writes to. A picture that stays still is drawn once; its memory is freed as soon as
//! the compositor has read it, and the program sleeps until a screen changes.

const std = @import("std");
const linux = std.os.linux;
const wayland = @import("wayland");
const wire = wayland.wire;
const socket = wayland.socket;
const Canvas = @import("Canvas.zig");
const priority = @import("priority.zig");
const Flowers = @import("Flowers.zig");
const Options = @import("Options.zig");
const gpu = @import("build_options").gpu;
const Shader = if (gpu) @import("Shader.zig") else void;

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
    texture: if (gpu) Shader.Texture else void = undefined,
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

    fn movePointer(screen: *Screen, to: ?[2]f32) void {
        screen.pointer = to;
        // One that stands still gets to look at it.
        if (screen.due == null) screen.due = now();
    }
};

fn readPoint(args: *wire.Reader) ![2]f32 {
    // In 256ths.
    const x: f32 = @floatFromInt(try args.readI32());
    const y: f32 = @floatFromInt(try args.readI32());
    return .{ x / 256, y / 256 };
}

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
    fd: linux.fd_t,
    out: socket.ByteQueue = .{},
    out_fds: socket.FdQueue = .{},
    next_id: u32 = wire.wl_display_id + 1,
    free_ids: std.ArrayList(u32) = .empty,

    registry: u32 = 0,
    /// Done once every global has been announced.
    announced: u32 = 0,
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
    options: Options,
    stats: ?Stats,

    fn newId(app: *App) u32 {
        if (app.free_ids.pop()) |id| return id;
        defer app.next_id += 1;
        return app.next_id;
    }

    fn send(app: *App, object: u32, opcode: u16, args: []const u32) !void {
        try wire.writeMessage(&app.out.buf, alloc, object, opcode, args);
    }

    fn bind(app: *App, name: u32, interface: []const u8, version: u32) !u32 {
        const id = app.newId();
        const out = &app.out.buf;
        const start = try wire.beginMessage(out, alloc, app.registry, wire.wl_registry.req_bind);
        try wire.writeU32(out, alloc, name);
        try wire.writeString(out, alloc, interface);
        try wire.writeU32(out, alloc, version);
        try wire.writeU32(out, alloc, id);
        wire.endMessage(out, start);
        return id;
    }

    fn handle(app: *App, message: wire.Message) !void {
        const object = message.header.object_id;
        const opcode = message.header.opcode;
        var args: wire.Reader = try .init(message.bytes);

        if (object == wire.wl_display_id) switch (opcode) {
            wire.wl_display.ev_error => {
                const id, const code = .{ try args.readU32(), try args.readU32() };
                std.log.err("the compositor refused object {d}: {s} (code {d})", .{ id, try args.readString() orelse "", code });
                return error.Protocol;
            },
            wire.wl_display.ev_delete_id => try app.free_ids.append(alloc, try args.readU32()),
            else => {},
        } else if (object == app.registry) switch (opcode) {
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
        } else if (object == app.announced) {
            inline for (@typeInfo(Globals).@"struct".field_names) |name| {
                if (@field(app.globals, name) == 0) {
                    std.log.err("the compositor has no {s}", .{name});
                    return error.Unsupported;
                }
            }
            if (gpu and app.dmabuf == 0) {
                std.log.err("the compositor has no zwp_linux_dmabuf_v1 version 4, which life and --shader need", .{});
                return error.Unsupported;
            }
            app.announced = 0;
            app.ready = true;
            for (app.screens.items) |*screen| try app.addSurface(screen);
        } else if (gpu and object == app.feedback) {
            try app.feedbackEvent(opcode, &args);
        } else if (object == app.seat) {
            const ev_capabilities = 0;
            const has_pointer = 1;
            if (opcode != ev_capabilities or try args.readU32() & has_pointer == 0 or app.pointer != 0) return;
            app.pointer = app.newId();
            try app.send(app.seat, wire.wl_seat.req_get_pointer, &.{app.pointer});
            if (app.cursor_shapes == 0) return;
            app.cursor_shape = app.newId();
            const req_get_pointer = 1;
            try app.send(app.cursor_shapes, req_get_pointer, &.{ app.cursor_shape, app.pointer });
        } else if (object == app.pointer) {
            try app.pointerEvent(opcode, &args);
        } else for (app.screens.items, 0..) |*screen, i| {
            if (object == screen.output) return outputEvent(screen, opcode, &args);
            if (object == screen.layer_surface) switch (opcode) {
                wire.zwlr_layer_surface_v1.ev_configure => {
                    try app.send(object, wire.zwlr_layer_surface_v1.req_ack_configure, &.{try args.readU32()});
                    screen.size = .{ try args.readU32(), try args.readU32() };
                    screen.needs_draw = true;
                    return;
                },
                wire.zwlr_layer_surface_v1.ev_closed => return app.removeScreen(i),
                else => return,
            };
            if (object == screen.frame) {
                screen.frame = 0;
                return;
            }
            for (&screen.buffers) |*slot| if (slot.*) |*buffer| {
                if (object == buffer.params) {
                    if (opcode == wire.zwp_linux_buffer_params_v1.ev_created) {
                        buffer.id = try args.readU32();
                        try app.send(object, wire.zwp_linux_buffer_params_v1.req_destroy, &.{});
                        buffer.params = 0;
                    } else if (gpu) {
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
        const ev_motion = 2;
        // Not every shader looks at it.
        const used = !gpu or (if (app.shader) |shader| shader.pointer >= 0 else false);
        switch (opcode) {
            wire.wl_pointer.ev_enter => {
                const serial = try args.readU32();
                const surface = try args.readU32();
                const at = try readPoint(args);
                for (app.screens.items) |*screen| {
                    if (used and screen.surface == surface) screen.movePointer(at);
                }
                const req_set_shape = 1;
                const default = 1;
                if (app.cursor_shape != 0) try app.send(app.cursor_shape, req_set_shape, &.{ serial, default });
            },
            ev_motion => {
                _ = try args.readU32();
                const at = try readPoint(args);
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
            app.seat = try app.bind(name, interface, 1);
            return;
        }
        if (std.mem.eql(u8, interface, "wp_cursor_shape_manager_v1")) {
            app.cursor_shapes = try app.bind(name, interface, 1);
            return;
        }
        if (std.mem.eql(u8, interface, "wl_output")) {
            if (version < 3) return error.OldCompositor;
            try app.screens.append(alloc, .{ .global = name, .output = try app.bind(name, interface, 3) });
            if (app.ready) try app.addSurface(&app.screens.items[app.screens.items.len - 1]);
            return;
        }
        if (gpu and std.mem.eql(u8, interface, "zwp_linux_dmabuf_v1")) {
            if (version < 4) return;
            app.dmabuf = try app.bind(name, interface, 4);
            app.feedback = app.newId();
            const req_get_default_feedback = 2;
            return app.send(app.dmabuf, req_get_default_feedback, &.{app.feedback});
        }
        if (std.mem.eql(u8, interface, "zwp_linux_dmabuf_v1") and version >= 3 and app.udmabuf >= 0) {
            app.dmabuf = try app.bind(name, interface, 3);
            return;
        }
        inline for (@typeInfo(Globals).@"struct".field_names) |wanted| {
            if (std.mem.eql(u8, interface, wanted)) {
                const needed = @field(Globals.versions, wanted);
                if (version < needed) return error.OldCompositor;
                @field(app.globals, wanted) = try app.bind(name, interface, needed);
            }
        }
    }

    /// zwp_linux_dmabuf_feedback_v1: which GPU to use, and which formats.
    fn feedbackEvent(app: *App, opcode: u16, args: *wire.Reader) !void {
        // Sent again when something changes, which a restart picks up.
        if (app.shader != null) return;
        switch (opcode) {
            0 => app.shader = try app.loadShader(), // done
            1 => app.formats_size = try args.readU32(), // format_table, whose descriptor `run` got
            2 => app.device = std.mem.bytesToValue(u64, try args.readArray()), // main_device
            else => {},
        }
    }

    fn loadShader(app: *App) !Shader {
        var arena: std.heap.ArenaAllocator = .init(alloc);
        const Format = extern struct { format: u32, _: u32, modifier: u64 };
        const table = try std.posix.mmap(null, app.formats_size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, app.formats, 0);
        defer std.posix.munmap(table);
        var modifiers: std.ArrayList(u64) = .empty;
        var implicit = false;
        for (std.mem.bytesAsSlice(Format, table)) |entry| {
            if (entry.format != Shader.format) continue;
            if (entry.modifier == Shader.implicit_modifier) implicit = true else try modifiers.append(arena.allocator(), entry.modifier);
        }
        const source = if (app.options.shader) |path| try readFile(arena.allocator(), path) else @embedFile("life.frag");
        return .init(arena.allocator(), source, try openGpu(app.device), modifiers.items, implicit);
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
        screen.surface = app.newId();
        try app.send(app.globals.wl_compositor, wire.wl_compositor.req_create_surface, &.{screen.surface});
        screen.viewport = app.newId();
        try app.send(app.globals.wp_viewporter, wire.wp_viewporter.req_get_viewport, &.{ screen.viewport, screen.surface });

        screen.layer_surface = app.newId();
        const out = &app.out.buf;
        const start = try wire.beginMessage(out, alloc, app.globals.zwlr_layer_shell_v1, wire.zwlr_layer_shell_v1.req_get_layer_surface);
        for ([_]u32{ screen.layer_surface, screen.surface, screen.output, @backingInt(wayland.Layer.background) }) |arg| {
            try wire.writeU32(out, alloc, arg);
        }
        try wire.writeString(out, alloc, "wallpaper");
        wire.endMessage(out, start);
        try app.send(screen.layer_surface, layer.req_set_anchor, &.{layer.anchor_top | layer.anchor_bottom | layer.anchor_left | layer.anchor_right});
        // Reach under panels that reserve space.
        try app.send(screen.layer_surface, layer.req_set_exclusive_zone, &.{@bitCast(@as(i32, -1))});

        if (app.options.hole == 0) {
            const region = app.newId();
            try app.send(app.globals.wl_compositor, wire.wl_compositor.req_create_region, &.{region});
            try app.send(screen.surface, wire.wl_surface.req_set_input_region, &.{region});
            try app.send(region, wire.wl_region.req_destroy, &.{});
        }
        // Without a buffer: asks for the size.
        try app.send(screen.surface, wire.wl_surface.req_commit, &.{});
    }

    fn removeScreen(app: *App, index: usize) !void {
        var screen = app.screens.swapRemove(index);
        if (screen.surface != 0) {
            try app.send(screen.viewport, wire.wp_viewport.req_destroy, &.{});
            try app.send(screen.layer_surface, wire.zwlr_layer_surface_v1.req_destroy, &.{});
            try app.send(screen.surface, wire.wl_surface.req_destroy, &.{});
        }
        for (&screen.buffers) |*slot| try app.freeBuffer(slot);
        screen.flowers.deinit();
        try app.send(screen.output, wire.wl_output.req_release, &.{});
    }

    fn drawScreen(app: *App, screen: *Screen) !void {
        if (gpu and app.shader == null) return;
        if (screen.due) |due| {
            if (screen.frame == 0 and now() >= due) screen.needs_draw = true;
        }
        if (!screen.needs_draw or screen.size[0] == 0 or screen.size[1] == 0 or screen.mode[0] == 0) return;
        const width, const height = if (screen.rotated) .{ screen.mode[1], screen.mode[0] } else screen.mode;

        // Both are busy only until the compositor releases one, which gets here again.
        const index: u1, const slot = for (&screen.buffers, 0..) |*slot, i| {
            // A shader may read the last picture.
            if (gpu and screen.pictures > 0 and i == screen.last) continue;
            if (slot.* == null or !slot.*.?.busy) break .{ @intCast(i), slot };
        } else return;
        // The compositor keeps reading a dmabuf, but is done with shared memory once it has a copy.
        // So a still picture is better off in shared memory, and so is the first, which may be one.
        const direct = screen.due != null and app.dmabuf != 0;
        if (slot.*) |buffer| {
            if (buffer.width != width or buffer.height != height or (!gpu and (buffer.dmabuf >= 0) != direct)) try app.freeBuffer(slot);
        }
        if (slot.* == null) slot.* = if (gpu) try app.newTexture(width, height) else try app.newBuffer(width, height, direct);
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
        const next: Canvas.Next = if (gpu) next: {
            const shader = app.shader.?;
            shader.draw(buffer.texture, if (screen.pictures > 0) last.?.texture else null, .{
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
        try app.send(screen.viewport, wire.wp_viewport.req_set_destination, &screen.size);
        if (gpu) {
            // OpenGL's first row is the lowest.
            const req_set_buffer_transform = 7;
            const flipped_180 = 6;
            try app.send(screen.surface, req_set_buffer_transform, &.{flipped_180});
        }
        try app.send(screen.surface, surface.req_attach, &.{ buffer.id, 0, 0 });
        try app.send(screen.surface, surface.req_damage_buffer, &.{ changed[0], changed[1], changed[2] - changed[0], changed[3] - changed[1] });
        if (screen.due != null) {
            screen.frame = app.newId();
            try app.send(screen.surface, surface.req_frame, &.{screen.frame});
        }
        try app.send(screen.surface, surface.req_commit, &.{});
        // A still picture needs only its own memory.
        const other = &screen.buffers[1 - index];
        if (screen.due == null) if (other.*) |b| if (!b.busy) try app.freeBuffer(other);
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
        const pool = app.newId();
        buffer.id = app.newId();
        try app.sendFd(memory);
        try app.send(app.globals.wl_shm, wire.wl_shm.req_create_pool, &.{ pool, size });
        try app.send(pool, wire.wl_shm_pool.req_create_buffer, &.{ buffer.id, 0, width, height, stride * 4, wire.wl_shm.format_xrgb8888 });
        try app.send(pool, wire.wl_shm_pool.req_destroy, &.{});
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
        const id = app.newId();
        try app.send(app.dmabuf, wire.zwp_linux_dmabuf_v1.req_create_params, &.{id});
        for (fds, offsets, strides, 0..) |fd, offset, stride, plane| {
            try app.sendFd(fd);
            try app.send(id, params.req_add, &.{ @intCast(plane), offset, stride, @truncate(modifier >> 32), @truncate(modifier) });
        }
        try app.send(id, params.req_create, &.{ width, height, xrgb8888, 0 });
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

    /// A descriptor for the next message that takes one: it travels beside the bytes.
    fn sendFd(app: *App, fd: linux.fd_t) !void {
        const copy = linux.fcntl(fd, linux.F.DUPFD_CLOEXEC, 0);
        if (linux.errno(copy) != .SUCCESS) return error.TooManyFiles;
        // Closed once sent.
        try app.out_fds.buf.append(alloc, @intCast(copy));
    }

    fn freeBuffer(app: *App, slot: *?Buffer) !void {
        const buffer = slot.* orelse return;
        if (buffer.id != 0) try app.send(buffer.id, wire.wl_buffer.req_destroy, &.{});
        if (buffer.params != 0) try app.send(buffer.params, wire.zwp_linux_buffer_params_v1.req_destroy, &.{});
        if (buffer.dmabuf >= 0) _ = linux.close(buffer.dmabuf);
        if (gpu) buffer.texture.deinit() else std.posix.munmap(@ptrCast(buffer.pixels));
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
        app.registry = app.newId();
        try app.send(wire.wl_display_id, wire.wl_display.req_get_registry, &.{app.registry});
        app.announced = app.newId();
        try app.send(wire.wl_display_id, wire.wl_display.req_sync, &.{app.announced});

        var in: [64 * 1024]u8 = undefined;
        var len: usize = 0;
        while (true) {
            // An error here also means a closed connection; reading first shows the reason.
            const send_error = socket.flush(app.fd, &app.out, &app.out_fds);
            var poll = [_]linux.pollfd{.{ .fd = app.fd, .events = linux.POLL.IN, .revents = 0 }};
            if (app.out.len() > 0) poll[0].events |= linux.POLL.OUT;
            if (send_error == null) _ = linux.poll(&poll, 1, app.timeout());

            // Only the table of formats comes with a descriptor.
            var fds: [1]linux.fd_t = undefined;
            switch (socket.recvWithFds(app.fd, in[len..], &fds)) {
                .data => |data| {
                    len += data.nbytes;
                    if (data.nfds > 0) {
                        if (app.formats >= 0) _ = linux.close(app.formats);
                        app.formats = fds[0];
                    }
                },
                .would_block => if (send_error != null) return error.Disconnected,
                .eof, .truncated, .err => return error.Disconnected,
            }
            var messages: wire.Messages = .{ .buf = in[0..len] };
            while (try messages.next()) |message| try app.handle(message);
            std.mem.copyForwards(u8, &in, in[messages.pos..len]);
            len -= messages.pos;

            for (app.screens.items) |*screen| try app.drawScreen(screen);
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

fn readFile(allocator: std.mem.Allocator, path: [:0]const u8) ![:0]const u8 {
    const file = try std.posix.openatZ(linux.AT.FDCWD, path, .{ .CLOEXEC = true }, 0);
    defer _ = linux.close(file);
    var bytes: std.ArrayList(u8) = .empty;
    while (true) {
        try bytes.ensureUnusedCapacity(allocator, 4096);
        const n = try std.posix.read(file, bytes.unusedCapacitySlice());
        if (n == 0) return bytes.toOwnedSliceSentinel(allocator, 0);
        bytes.items.len += n;
    }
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

/// `--stats`, and `--name value` for each of Options.zig.
fn parseArgs(args: []const [*:0]const u8, options: *Options, stats: *?Stats) !void {
    var i: usize = 0;
    next: while (i < args.len) : (i += 1) {
        const arg = std.mem.span(args[i]);
        if (std.mem.eql(u8, arg, "--stats")) {
            stats.* = .start();
            continue;
        }
        inline for (@typeInfo(Options).@"struct".field_names) |name| {
            if (std.mem.eql(u8, arg, "--" ++ name)) {
                i += 1;
                if (i == args.len) return error.Usage;
                const field = &@field(options, name);
                const T = @TypeOf(field.*);
                const value = std.mem.span(args[i]);
                field.* = switch (@typeInfo(T)) {
                    .optional => value,
                    .@"enum" => std.meta.stringToEnum(T, value) orelse return error.Usage,
                    else => try std.fmt.parseInt(T, value, 10),
                };
                continue :next;
            }
        }
        return error.Usage;
    }
}

pub fn main(init: std.process.Init.Minimal) u8 {
    var options: Options = .{};
    var stats: ?Stats = null;
    parseArgs(init.args.vector[1..], &options, &stats) catch {
        std.debug.print("Usage: md-wallpaper [--stats]", .{});
        inline for (@typeInfo(Options).@"struct".field_names) |name| {
            const T = @FieldType(Options, name);
            std.debug.print(" [--{s} ", .{name});
            if (@typeInfo(T) == .@"enum") {
                for (std.enums.values(T), 0..) |value, n| std.debug.print("{s}{t}", .{ if (n == 0) "" else "|", value });
            } else std.debug.print("{s}", .{if (@typeInfo(T) == .optional) "FILE" else "N"});
            std.debug.print("]", .{});
        }
        std.debug.print("\n", .{});
        return 2;
    };

    if (!gpu and (options.shader != null or options.preset == .life)) {
        // The same program, with the graphics driver's libraries, installed beside this one.
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const len = linux.readlink("/proc/self/exe", &buf, buf.len - "-shader".len - 1);
        if (linux.errno(len) == .SUCCESS) {
            const path = std.fmt.bufPrintSentinel(buf[len..], "-shader", .{}, 0) catch unreachable;
            _ = linux.execve(buf[0 .. len + path.len :0], @ptrCast(init.args.vector.ptr), @ptrCast(init.environ.block.slice.ptr));
        }
        std.log.err("life and --shader need md-wallpaper-shader beside md-wallpaper: `make` builds it if the EGL, OpenGL ES and GBM headers are installed. --preset flowers works without", .{});
        return 1;
    }

    // Before the clocks start, and after the arguments, whose errors belong in the foreground.
    priority.drop();
    if (stats != null) stats = .start();
    const runtime_dir = init.environ.getPosix("XDG_RUNTIME_DIR") orelse "";
    const display = init.environ.getPosix("WAYLAND_DISPLAY") orelse "wayland-0";
    var path_buf: [socket.max_un_path]u8 = undefined;
    const path = socket.displayPath(&path_buf, runtime_dir, display) catch display;
    const fd = socket.connect(path) catch |err| {
        std.log.err("no Wayland compositor at {s}: {t}", .{ path, err });
        return 1;
    };
    var app: App = .{ .fd = fd, .udmabuf = openUdmabuf(), .started = now(), .options = options, .stats = stats };
    app.run() catch |err| {
        std.log.err("stopped: {t}", .{err});
        return 1;
    };
}
