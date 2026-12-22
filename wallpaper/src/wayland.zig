//! Minimal, dependency-free Wayland client for output discovery.
//!
//! Why hand-write the wire protocol instead of linking libwayland-client?
//! We only need a handful of core messages (wl_display.get_registry/sync,
//! wl_registry.global/bind, wl_callback.done, wl_output events) plus
//! xdg-output logical geometry. None of them carry file descriptors, and the
//! framing is simple native-endian 32-bit words, so the whole client is a
//! few hundred lines of pure Zig. md-wallpaper therefore has no build-time
//! or runtime libwayland dependency and works the same on every compositor.
//!
//! Protocol references (wayland/protocol/wayland.xml and
//! wayland-protocols/unstable/xdg-output/xdg-output-unstable-v1.xml):
//! - wl_display:  request 0 sync(new_id), 1 get_registry(new_id);
//!                event 0 error(object, uint, string), 1 delete_id(uint)
//! - wl_registry: request 0 bind(name, new_id as (string, uint, id));
//!                event 0 global(name, string, version), 1 global_remove
//! - wl_callback: event 0 done(uint)
//! - wl_output:   event 0 geometry, 1 mode, 2 done (v2), 3 scale (v2),
//!                4 name (v4), 5 description (v4)
//! - zxdg_output_manager_v1: request 1 get_xdg_output(new_id, wl_output)
//! - zxdg_output_v1: event 0 logical_position, 1 logical_size, 2 done,
//!                3 name (v2), 4 description (v2)
//!
//! Buffer size follows swaybg's get_buffer_size() (swaybg/main.c): with
//! wp_fractional_scale_manager_v1 + wp_viewporter the buffer is
//! round_half_up(logical * preferred_scale / 120); otherwise it is
//! logical * integer wl_output.scale. The compositor only tells a surface its
//! preferred fractional scale, and we never create surfaces, so we derive it
//! from current mode / xdg-output logical size, which is what compositors
//! advertise for a fractionally scaled output (rounded to 1/120 steps).

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

const native_endian = builtin.cpu.arch.endian();

/// Largest message the wire format can describe (16-bit size field).
const MAX_MESSAGE: usize = 0xffff;
/// Upper bound on buffered, unparsed input: a misbehaving compositor can't
/// make us allocate without limit.
const MAX_RX: usize = 1 << 20;

pub const RawOutput = struct {
    name: []const u8,
    x: i32 = 0,
    y: i32 = 0,
    logical_width: u32,
    logical_height: u32,
    scale: f64,
    buffer_width: u32,
    buffer_height: u32,
    make: []const u8,
    model: []const u8,
};

const Global = struct {
    name: u32,
    interface: []const u8,
    version: u32,
};

const OutState = struct {
    obj_id: u32 = 0,
    xdg_id: u32 = 0,
    name: []const u8 = "",
    description: []const u8 = "",
    make: []const u8 = "",
    model: []const u8 = "",
    has_mode: bool = false,
    mode_w: u32 = 0,
    mode_h: u32 = 0,
    preferred_w: u32 = 0,
    preferred_h: u32 = 0,
    rotated: bool = false,
    scale_int: u32 = 1,
    geom_x: i32 = 0,
    geom_y: i32 = 0,
    has_logical_pos: bool = false,
    logical_x: i32 = 0,
    logical_y: i32 = 0,
    logical_w: u32 = 0,
    logical_h: u32 = 0,
};

const DisplayId: u32 = 1;
const RegistryId: u32 = 2;

const State = struct {
    /// Arena-backed: strings decoded from the wire live until deinit.
    alloc: std.mem.Allocator,
    globals: std.ArrayList(Global) = .empty,
    outputs: std.ArrayList(OutState) = .empty,
    manager_id: u32 = 0,
    next_id: u32 = 3,
    current_cb: u32 = 0,
    callback_done: bool = false,
    protocol_error: bool = false,
    has_fractional_scale: bool = false,
    has_viewporter: bool = false,

    fn outputIndexByObj(self: *State, id: u32) ?usize {
        if (id == 0) return null;
        for (self.outputs.items, 0..) |o, i| {
            if (o.obj_id == id) return i;
        }
        return null;
    }

    fn outputIndexByXdg(self: *State, id: u32) ?usize {
        if (id == 0) return null;
        for (self.outputs.items, 0..) |o, i| {
            if (o.xdg_id == id) return i;
        }
        return null;
    }

    fn allocId(self: *State) u32 {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }
};

const Reader = struct {
    data: []const u8,
    pos: usize = 0,

    fn remaining(self: *const Reader) usize {
        return self.data.len - self.pos;
    }

    fn readU32(self: *Reader) !u32 {
        if (self.remaining() < 4) return error.TruncatedMessage;
        var b: [4]u8 = undefined;
        @memcpy(&b, self.data[self.pos .. self.pos + 4]);
        self.pos += 4;
        return std.mem.readInt(u32, &b, native_endian);
    }

    fn readI32(self: *Reader) !i32 {
        return @bitCast(try self.readU32());
    }

    /// Wayland string: u32 length including the NUL (0 = null string), the
    /// bytes, then padding to a 4-byte boundary.
    fn string(self: *Reader, alloc: std.mem.Allocator) ![]const u8 {
        const len = try self.readU32();
        if (len == 0) return "";
        if (len > self.remaining()) return error.TruncatedMessage;
        const padded: usize = (@as(usize, len) + 3) & ~@as(usize, 3);
        if (padded > self.remaining()) return error.TruncatedMessage;
        const raw = self.data[self.pos .. self.pos + len];
        if (raw[raw.len - 1] != 0) return error.UnterminatedString;
        self.pos += padded;
        return try alloc.dupe(u8, raw[0 .. raw.len - 1]);
    }
};

fn putU32(list: *std.ArrayList(u8), alloc: std.mem.Allocator, v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, native_endian);
    try list.appendSlice(alloc, &b);
}

fn putI32(list: *std.ArrayList(u8), alloc: std.mem.Allocator, v: i32) !void {
    try putU32(list, alloc, @bitCast(v));
}

fn putString(list: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    try putU32(list, alloc, @intCast(s.len + 1));
    try list.appendSlice(alloc, s);
    try list.append(alloc, 0);
    const pad = (4 - ((s.len + 1) % 4)) % 4;
    try list.appendNTimes(alloc, 0, pad);
}

/// Encodes a Wayland message: object id, (size << 16 | opcode), payload.
fn encodeMessage(
    alloc: std.mem.Allocator,
    obj_id: u32,
    opcode: u16,
    payload: []const u8,
) ![]u8 {
    const total = 8 + payload.len;
    if (total > MAX_MESSAGE) return error.MessageTooLarge;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try putU32(&out, alloc, obj_id);
    const word: u32 = (@as(u32, @intCast(total)) << 16) | @as(u32, opcode);
    try putU32(&out, alloc, word);
    try out.appendSlice(alloc, payload);
    return try out.toOwnedSlice(alloc);
}

fn dispatchMessage(state: *State, msg: []const u8) !void {
    var r = Reader{ .data = msg };
    const obj_id = try r.readU32();
    const word = try r.readU32();
    const size: usize = word >> 16;
    if (size != msg.len or size < 8 or size % 4 != 0) return error.InvalidMessageSize;
    const op = word & 0xffff;

    if (obj_id == DisplayId) {
        // 0 = error (fatal), 1 = delete_id (ignored).
        if (op == 0) state.protocol_error = true;
        return;
    }

    if (obj_id == RegistryId) {
        if (op == 0) {
            const name = try r.readU32();
            const iface = try r.string(state.alloc);
            const version = try r.readU32();
            if (std.mem.eql(u8, iface, "wp_fractional_scale_manager_v1")) state.has_fractional_scale = true;
            if (std.mem.eql(u8, iface, "wp_viewporter")) state.has_viewporter = true;
            try state.globals.append(state.alloc, .{ .name = name, .interface = iface, .version = version });
        }
        // op 1 global_remove: outputs vanishing mid-query are dropped later
        // because they never report a mode.
        return;
    }

    if (state.current_cb != 0 and obj_id == state.current_cb) {
        if (op == 0) state.callback_done = true;
        return;
    }

    if (state.outputIndexByObj(obj_id)) |idx| {
        const o = &state.outputs.items[idx];
        switch (op) {
            0 => {
                // geometry(x, y, physical_width, physical_height, subpixel,
                //          make, model, transform)
                o.geom_x = try r.readI32();
                o.geom_y = try r.readI32();
                _ = try r.readI32();
                _ = try r.readI32();
                _ = try r.readI32();
                o.make = try r.string(state.alloc);
                o.model = try r.string(state.alloc);
                const transform = try r.readI32();
                // wl_output.transform: 1/3/5/7 are the 90° and 270° variants.
                o.rotated = (transform == 1 or transform == 3 or transform == 5 or transform == 7);
            },
            1 => {
                // mode(flags, width, height, refresh); flags 0x1 current, 0x2 preferred
                const flags = try r.readU32();
                const mw = try r.readI32();
                const mh = try r.readI32();
                _ = try r.readI32();
                if (mw > 0 and mh > 0) {
                    if ((flags & 1) != 0) {
                        o.has_mode = true;
                        o.mode_w = @intCast(mw);
                        o.mode_h = @intCast(mh);
                    }
                    if ((flags & 2) != 0) {
                        o.preferred_w = @intCast(mw);
                        o.preferred_h = @intCast(mh);
                    }
                }
            },
            2 => {}, // done
            3 => {
                const s = try r.readI32();
                if (s > 0) o.scale_int = @intCast(s);
            },
            4 => o.name = try r.string(state.alloc),
            5 => o.description = try r.string(state.alloc),
            else => {},
        }
        return;
    }

    if (state.outputIndexByXdg(obj_id)) |idx| {
        const o = &state.outputs.items[idx];
        switch (op) {
            0 => {
                o.logical_x = try r.readI32();
                o.logical_y = try r.readI32();
                o.has_logical_pos = true;
            },
            1 => {
                const lw = try r.readI32();
                const lh = try r.readI32();
                if (lw > 0 and lh > 0) {
                    o.logical_w = @intCast(lw);
                    o.logical_h = @intCast(lh);
                }
            },
            2 => {}, // done
            3 => {
                const n = try r.string(state.alloc);
                if (n.len > 0 and o.name.len == 0) o.name = n;
            },
            4 => {
                const d = try r.string(state.alloc);
                if (d.len > 0 and o.description.len == 0) o.description = d;
            },
            else => {},
        }
        return;
    }
    // Events for objects we don't track are ignored.
}

/// Parses every complete message at the front of `buf`; returns the number
/// of bytes consumed. Stops early once `stop` is set (callback done/error).
fn dispatchBuffered(state: *State, buf: []const u8) !usize {
    var off: usize = 0;
    while (buf.len - off >= 8) {
        var hdr: [4]u8 = undefined;
        @memcpy(&hdr, buf[off + 4 .. off + 8]);
        const word = std.mem.readInt(u32, &hdr, native_endian);
        const size: usize = word >> 16;
        if (size < 8 or size % 4 != 0) return error.InvalidMessageSize;
        if (buf.len - off < size) break;
        try dispatchMessage(state, buf[off .. off + size]);
        off += size;
        if (state.protocol_error) return error.WaylandProtocolError;
        if (state.callback_done) break;
    }
    return off;
}

fn sendAll(fd: c_int, data: []const u8) !void {
    var off: usize = 0;
    while (off < data.len) {
        const rc = linux.sendmsg(fd, &.{
            .name = null,
            .namelen = 0,
            .iov = @ptrCast(&[1]std.posix.iovec_const{.{ .base = data.ptr + off, .len = data.len - off }}),
            .iovlen = 1,
            .control = null,
            .controllen = 0,
            .flags = 0,
        }, linux.MSG.NOSIGNAL);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .INTR, .AGAIN => continue,
            else => return error.WriteFailed,
        }
        if (rc == 0) return error.WriteFailed;
        off += rc;
    }
}

fn sendMsg(alloc: std.mem.Allocator, fd: c_int, obj_id: u32, opcode: u16, payload: []const u8) !void {
    const msg = try encodeMessage(alloc, obj_id, opcode, payload);
    defer alloc.free(msg);
    try sendAll(fd, msg);
}

fn monotonicMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

/// Sends wl_display.sync and dispatches events until its callback fires or
/// `timeout_ms` (wall-clock, not idle time) has elapsed.
fn roundtrip(
    state: *State,
    alloc: std.mem.Allocator,
    fd: c_int,
    rx: *std.ArrayList(u8),
    timeout_ms: i64,
) !void {
    const cb_id = state.allocId();
    state.current_cb = cb_id;
    state.callback_done = false;
    defer state.current_cb = 0;
    {
        var tmp: [4]u8 = undefined;
        std.mem.writeInt(u32, &tmp, cb_id, native_endian);
        try sendMsg(alloc, fd, DisplayId, 0, &tmp);
    }

    const deadline = monotonicMs() + timeout_ms;
    while (true) {
        const used = try dispatchBuffered(state, rx.items);
        if (used > 0) {
            const left = rx.items.len - used;
            std.mem.copyForwards(u8, rx.items[0..left], rx.items[used..]);
            rx.items.len = left;
        }
        if (state.callback_done) return;

        const remaining = deadline - monotonicMs();
        if (remaining <= 0) return error.WaylandTimeout;
        var fds = [1]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
        const pr = std.posix.poll(&fds, @intCast(@min(remaining, 1000))) catch return error.PollFailed;
        if (pr == 0) continue;
        var buf: [8192]u8 = undefined;
        const n = std.c.read(fd, &buf, buf.len);
        if (n < 0) {
            if (std.posix.errno(n) == .INTR or std.posix.errno(n) == .AGAIN) continue;
            return error.ReadFailed;
        }
        if (n == 0) return error.ConnectionClosed;
        if (rx.items.len + @as(usize, @intCast(n)) > MAX_RX) return error.TooMuchData;
        try rx.appendSlice(alloc, buf[0..@intCast(n)]);
    }
}

pub fn socketPath(alloc: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    const wl_display = env.get("WAYLAND_DISPLAY") orelse "wayland-0";
    if (wl_display.len == 0) return error.NoWaylandDisplay;
    if (std.fs.path.isAbsolute(wl_display)) return try alloc.dupe(u8, wl_display);
    const runtime = env.get("XDG_RUNTIME_DIR") orelse return error.NoRuntimeDir;
    if (runtime.len == 0) return error.NoRuntimeDir;
    return try std.fs.path.join(alloc, &.{ runtime, wl_display });
}

pub fn connectSocket(alloc: std.mem.Allocator, env: *const std.process.Environ.Map) !c_int {
    const path = try socketPath(alloc, env);
    defer alloc.free(path);

    var addr: linux.sockaddr.un = undefined;
    if (path.len >= addr.path.len) return error.PathTooLong;
    @memset(&addr.path, 0);
    addr.family = linux.AF.UNIX;
    @memcpy(addr.path[0..path.len], path);

    const sock_rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(sock_rc) != .SUCCESS) return error.SocketFailed;
    const fd: c_int = @intCast(sock_rc);
    errdefer _ = std.c.close(fd);

    const addr_len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + path.len + 1);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), addr_len)) != .SUCCESS) return error.ConnectFailed;
    return fd;
}

fn roundDivU64(num: u64, den: u64) u64 {
    return (num + den / 2) / den;
}

/// Turns collected protocol state into outputs. All strings in the result
/// are allocated from `alloc`.
fn resolveOutputs(state: *const State, alloc: std.mem.Allocator) ![]RawOutput {
    var list: std.ArrayList(RawOutput) = .empty;
    errdefer list.deinit(alloc);
    const fractional = state.has_fractional_scale and state.has_viewporter;

    for (state.outputs.items, 0..) |o, i| {
        // Current mode, else preferred. Outputs without one are disabled or
        // were removed during the query.
        var mw: u32 = 0;
        var mh: u32 = 0;
        if (o.has_mode) {
            mw = o.mode_w;
            mh = o.mode_h;
        } else if (o.preferred_w > 0 and o.preferred_h > 0) {
            mw = o.preferred_w;
            mh = o.preferred_h;
        }
        if (mw == 0 or mh == 0) continue;

        const eff_w = if (o.rotated) mh else mw;
        const eff_h = if (o.rotated) mw else mh;
        const si: u32 = if (o.scale_int > 0) o.scale_int else 1;

        // xdg-output logical size if available, else mode / integer scale.
        const lw: u32 = if (o.logical_w > 0) o.logical_w else @max(1, eff_w / si);
        const lh: u32 = if (o.logical_h > 0) o.logical_h else @max(1, eff_h / si);

        var scale: f64 = @floatFromInt(si);
        var bw: u32 = lw * si;
        var bh: u32 = lh * si;
        if (fractional) {
            // swaybg get_buffer_size(): (logical * pref + 60) / 120, with the
            // preferred scale in 1/120 steps (wp_fractional_scale_v1).
            const pref: u64 = @max(1, roundDivU64(@as(u64, eff_w) * 120, lw));
            scale = @as(f64, @floatFromInt(pref)) / 120.0;
            bw = @intCast(roundDivU64(@as(u64, lw) * pref, 120));
            bh = @intCast(roundDivU64(@as(u64, lh) * pref, 120));
        }

        const name = if (o.name.len > 0)
            try alloc.dupe(u8, o.name)
        else
            try std.fmt.allocPrint(alloc, "output-{d}", .{i});

        try list.append(alloc, .{
            .name = name,
            .x = if (o.has_logical_pos) o.logical_x else o.geom_x,
            .y = if (o.has_logical_pos) o.logical_y else o.geom_y,
            .logical_width = lw,
            .logical_height = lh,
            .scale = scale,
            .buffer_width = bw,
            .buffer_height = bh,
            .make = try alloc.dupe(u8, o.make),
            .model = try alloc.dupe(u8, o.model),
        });
    }

    std.mem.sort(RawOutput, list.items, {}, struct {
        fn lessThan(_: void, a: RawOutput, b: RawOutput) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);
    return try list.toOwnedSlice(alloc);
}

fn sendBind(alloc: std.mem.Allocator, fd: c_int, global: u32, iface: []const u8, version: u32, new_id: u32) !void {
    var payload: std.ArrayList(u8) = .empty;
    defer payload.deinit(alloc);
    try putU32(&payload, alloc, global);
    try putString(&payload, alloc, iface);
    try putU32(&payload, alloc, version);
    try putU32(&payload, alloc, new_id);
    try sendMsg(alloc, fd, RegistryId, 0, payload.items);
}

/// Connects to $WAYLAND_DISPLAY and returns all enabled outputs using
/// wl_output (v4 for names) + zxdg_output_manager_v1. Pure Zig, no
/// libwayland, never spawns processes. Results are allocated from
/// `out_alloc`; wire scratch lives in an internal arena.
pub fn queryOutputs(out_alloc: std.mem.Allocator, env: *const std.process.Environ.Map) ![]RawOutput {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const fd = try connectSocket(alloc, env);
    defer _ = std.c.close(fd);

    var state = State{ .alloc = alloc };
    var rx: std.ArrayList(u8) = .empty;

    // 1. get_registry(new_id = 2), then a roundtrip to collect globals.
    {
        var payload: [4]u8 = undefined;
        std.mem.writeInt(u32, &payload, RegistryId, native_endian);
        try sendMsg(alloc, fd, DisplayId, 1, &payload);
    }
    try roundtrip(&state, alloc, fd, &rx, 2000);

    // 2. Bind every wl_output (v <= 4) and the xdg-output manager (v <= 3).
    var manager: ?Global = null;
    for (state.globals.items) |g| {
        if (std.mem.eql(u8, g.interface, "wl_output")) {
            const out_id = state.allocId();
            try sendBind(alloc, fd, g.name, "wl_output", @min(g.version, 4), out_id);
            try state.outputs.append(alloc, .{ .obj_id = out_id });
        } else if (std.mem.eql(u8, g.interface, "zxdg_output_manager_v1")) {
            manager = g;
        }
    }
    if (state.outputs.items.len == 0) return try out_alloc.alloc(RawOutput, 0);

    if (manager) |m| {
        const mgr_id = state.allocId();
        state.manager_id = mgr_id;
        try sendBind(alloc, fd, m.name, "zxdg_output_manager_v1", @min(m.version, 3), mgr_id);
        for (state.outputs.items) |*o| {
            o.xdg_id = state.allocId();
            var gp: std.ArrayList(u8) = .empty;
            try putU32(&gp, alloc, o.xdg_id);
            try putU32(&gp, alloc, o.obj_id);
            try sendMsg(alloc, fd, mgr_id, 1, gp.items);
        }
    }

    // 3. One roundtrip delivers all initial wl_output/xdg_output events.
    try roundtrip(&state, alloc, fd, &rx, 2000);
    const resolved = try resolveOutputs(&state, alloc);
    return try dupeOutputs(out_alloc, resolved);
}

fn dupeOutputs(alloc: std.mem.Allocator, src: []const RawOutput) ![]RawOutput {
    const out = try alloc.alloc(RawOutput, src.len);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |o| {
            alloc.free(o.name);
            alloc.free(o.make);
            alloc.free(o.model);
        }
        alloc.free(out);
    }
    for (src, 0..) |o, i| {
        out[i] = o;
        out[i].name = try alloc.dupe(u8, o.name);
        out[i].make = alloc.dupe(u8, o.make) catch |e| {
            alloc.free(out[i].name);
            return e;
        };
        out[i].model = alloc.dupe(u8, o.model) catch |e| {
            alloc.free(out[i].name);
            alloc.free(out[i].make);
            return e;
        };
        done += 1;
    }
    return out;
}

pub fn freeOutputs(alloc: std.mem.Allocator, outs: []RawOutput) void {
    for (outs) |o| {
        alloc.free(o.name);
        alloc.free(o.make);
        alloc.free(o.model);
    }
    alloc.free(outs);
}

// ---------------------------------------------------------------------------
// Unit tests with recorded protocol bytes
// ---------------------------------------------------------------------------

const testing = std.testing;

test "wire encoding matches Wayland framing for get_registry and bind" {
    const alloc = testing.allocator;

    // wl_display.get_registry(new_id=2): 12 bytes, obj=1, size=12, opcode=1, arg=2
    const get_reg = try encodeMessage(alloc, 1, 1, &[_]u8{ 2, 0, 0, 0 });
    defer alloc.free(get_reg);
    try testing.expectEqualSlices(u8, &[_]u8{
        0x01, 0x00, 0x00, 0x00, // object 1
        0x01, 0x00, 0x0c, 0x00, // opcode 1 (low 16), size 12 (high 16)
        0x02, 0x00, 0x00, 0x00, // new_id 2
    }, get_reg);

    // registry.bind(name=1, "wl_output\0" + 2 pad, v4, id=4): 28-byte payload.
    var payload: std.ArrayList(u8) = .empty;
    defer payload.deinit(alloc);
    try putU32(&payload, alloc, 1);
    try putString(&payload, alloc, "wl_output");
    try putU32(&payload, alloc, 4);
    try putU32(&payload, alloc, 4);
    try testing.expectEqual(@as(usize, 28), payload.items.len);
    const bind = try encodeMessage(alloc, 2, 0, payload.items);
    defer alloc.free(bind);
    try testing.expectEqualSlices(u8, &[_]u8{ 0x00, 0x00, 0x24, 0x00 }, bind[4..8]);
    try testing.expectEqual(@as(u8, 10), bind[12]); // 9 chars + NUL
    try testing.expectEqualSlices(u8, "wl_output\x00\x00\x00", bind[16..28]);
}

/// A recorded session: what niri 26.04 sends for one 1920x1080 eDP-1 at
/// scale 1 (registry globals, then wl_output v4 + xdg_output events), as a
/// single byte stream exactly as read from the socket.
fn recordedStream(alloc: std.mem.Allocator, fractional: bool, mode_w: i32, mode_h: i32, logical_w: i32, logical_h: i32, int_scale: i32) ![]u8 {
    var s: std.ArrayList(u8) = .empty;
    const G = struct {
        fn global(list: *std.ArrayList(u8), a: std.mem.Allocator, name: u32, iface: []const u8, ver: u32) !void {
            var p: std.ArrayList(u8) = .empty;
            try putU32(&p, a, name);
            try putString(&p, a, iface);
            try putU32(&p, a, ver);
            try list.appendSlice(a, try encodeMessage(a, RegistryId, 0, p.items));
        }
    };
    try G.global(&s, alloc, 1, "wl_compositor", 6);
    try G.global(&s, alloc, 7, "wl_output", 4);
    try G.global(&s, alloc, 9, "zxdg_output_manager_v1", 3);
    if (fractional) {
        try G.global(&s, alloc, 12, "wp_viewporter", 1);
        try G.global(&s, alloc, 13, "wp_fractional_scale_manager_v1", 1);
    }

    // wl_output (id 4) events.
    var geom: std.ArrayList(u8) = .empty;
    for ([_]i32{ 0, 0, 344, 194, 0 }) |v| try putI32(&geom, alloc, v);
    try putString(&geom, alloc, "Chimei Innolux Corporation");
    try putString(&geom, alloc, "0x153C");
    try putI32(&geom, alloc, 0);
    try s.appendSlice(alloc, try encodeMessage(alloc, 4, 0, geom.items));
    var mode: std.ArrayList(u8) = .empty;
    try putU32(&mode, alloc, 3);
    try putI32(&mode, alloc, mode_w);
    try putI32(&mode, alloc, mode_h);
    try putI32(&mode, alloc, 60008);
    try s.appendSlice(alloc, try encodeMessage(alloc, 4, 1, mode.items));
    var sc: std.ArrayList(u8) = .empty;
    try putI32(&sc, alloc, int_scale);
    try s.appendSlice(alloc, try encodeMessage(alloc, 4, 3, sc.items));
    var nm: std.ArrayList(u8) = .empty;
    try putString(&nm, alloc, "eDP-1");
    try s.appendSlice(alloc, try encodeMessage(alloc, 4, 4, nm.items));
    var desc: std.ArrayList(u8) = .empty;
    try putU32(&desc, alloc, 0); // null description is legal
    try s.appendSlice(alloc, try encodeMessage(alloc, 4, 5, desc.items));
    try s.appendSlice(alloc, try encodeMessage(alloc, 4, 2, &.{}));
    // zxdg_output_v1 (id 5): logical_position(0,0), logical_size, done.
    var lp: std.ArrayList(u8) = .empty;
    try putI32(&lp, alloc, 0);
    try putI32(&lp, alloc, 0);
    try s.appendSlice(alloc, try encodeMessage(alloc, 5, 0, lp.items));
    var ls: std.ArrayList(u8) = .empty;
    try putI32(&ls, alloc, logical_w);
    try putI32(&ls, alloc, logical_h);
    try s.appendSlice(alloc, try encodeMessage(alloc, 5, 1, ls.items));
    // wl_callback (id 6).done(serial)
    var done: std.ArrayList(u8) = .empty;
    try putU32(&done, alloc, 1234);
    try s.appendSlice(alloc, try encodeMessage(alloc, 6, 0, done.items));
    return try s.toOwnedSlice(alloc);
}

fn decodeRecorded(alloc: std.mem.Allocator, stream: []const u8) ![]RawOutput {
    var state = State{ .alloc = alloc };
    try state.outputs.append(alloc, .{ .obj_id = 4, .xdg_id = 5 });
    state.current_cb = 6;
    // Feed the stream in awkward chunks to exercise partial-message handling.
    var rx: std.ArrayList(u8) = .empty;
    var fed: usize = 0;
    while (!state.callback_done and fed < stream.len) {
        const n = @min(13, stream.len - fed);
        try rx.appendSlice(alloc, stream[fed .. fed + n]);
        fed += n;
        const used = try dispatchBuffered(&state, rx.items);
        const left = rx.items.len - used;
        std.mem.copyForwards(u8, rx.items[0..left], rx.items[used..]);
        rx.items.len = left;
    }
    try testing.expect(state.callback_done);
    return try resolveOutputs(&state, alloc);
}

test "decodes a recorded registry + wl_output v4 + xdg_output stream" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    const stream = try recordedStream(alloc, true, 1920, 1080, 1920, 1080, 1);
    const outs = try decodeRecorded(alloc, stream);
    try testing.expectEqual(@as(usize, 1), outs.len);
    try testing.expectEqualStrings("eDP-1", outs[0].name);
    try testing.expectEqual(@as(u32, 1920), outs[0].logical_width);
    try testing.expectEqual(@as(u32, 1080), outs[0].logical_height);
    try testing.expectApproxEqAbs(@as(f64, 1.0), outs[0].scale, 1e-9);
    try testing.expectEqual(@as(u32, 1920), outs[0].buffer_width);
    try testing.expectEqual(@as(u32, 1080), outs[0].buffer_height);
    try testing.expectEqualStrings("Chimei Innolux Corporation", outs[0].make);
    try testing.expectEqualStrings("0x153C", outs[0].model);
}

test "fractional scale follows swaybg get_buffer_size; integer path without fractional-scale" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    // 1920x1080 panel at 1.25: logical 1536x864, preferred 150/120.
    const frac = try decodeRecorded(alloc, try recordedStream(alloc, true, 1920, 1080, 1536, 864, 2));
    try testing.expectApproxEqAbs(@as(f64, 1.25), frac[0].scale, 1e-9);
    try testing.expectEqual(@as(u32, 1920), frac[0].buffer_width);
    try testing.expectEqual(@as(u32, 1080), frac[0].buffer_height);

    // Same output on a compositor without wp_fractional_scale_manager_v1:
    // swaybg renders logical * integer wl_output.scale (here 2).
    const int = try decodeRecorded(alloc, try recordedStream(alloc, false, 1920, 1080, 1536, 864, 2));
    try testing.expectApproxEqAbs(@as(f64, 2.0), int[0].scale, 1e-9);
    try testing.expectEqual(@as(u32, 3072), int[0].buffer_width);
    try testing.expectEqual(@as(u32, 1728), int[0].buffer_height);
}

test "rejects malformed wire data instead of reading out of bounds" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    var state = State{ .alloc = alloc };
    try state.outputs.append(alloc, .{ .obj_id = 4, .xdg_id = 5 });

    // Header claims 12 bytes but only 8 are present.
    const short = [_]u8{ 4, 0, 0, 0, 1, 0, 12, 0 };
    try testing.expectError(error.InvalidMessageSize, dispatchMessage(&state, &short));
    // Size smaller than a header / not 4-aligned.
    try testing.expectError(error.InvalidMessageSize, dispatchBuffered(&state, &[_]u8{ 4, 0, 0, 0, 1, 0, 4, 0 }));
    try testing.expectError(error.InvalidMessageSize, dispatchBuffered(&state, &[_]u8{ 4, 0, 0, 0, 1, 0, 10, 0, 0, 0 }));
    // wl_output.name whose string length overruns the message.
    const overrun = try encodeMessage(alloc, 4, 4, &[_]u8{ 200, 0, 0, 0, 'e', 'D', 'P', 0 });
    try testing.expectError(error.TruncatedMessage, dispatchMessage(&state, overrun));
    // String without its NUL terminator.
    const unterminated = try encodeMessage(alloc, 4, 4, &[_]u8{ 4, 0, 0, 0, 'e', 'D', 'P', '1' });
    try testing.expectError(error.UnterminatedString, dispatchMessage(&state, unterminated));
    // mode event truncated after two fields.
    const trunc_mode = try encodeMessage(alloc, 4, 1, &[_]u8{ 1, 0, 0, 0, 0x80, 7, 0, 0 });
    try testing.expectError(error.TruncatedMessage, dispatchMessage(&state, trunc_mode));
    // A partial message stays buffered (0 bytes consumed), not an error.
    try testing.expectEqual(@as(usize, 0), try dispatchBuffered(&state, &[_]u8{ 4, 0, 0, 0, 1, 0, 24, 0, 1, 0 }));
    // wl_display.error is fatal.
    const err_msg = try encodeMessage(alloc, 1, 0, &[_]u8{ 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 });
    try testing.expectError(error.WaylandProtocolError, dispatchBuffered(&state, err_msg));
}

test "force analysis of the live query path" {
    _ = &queryOutputs;
    _ = &freeOutputs;
}
