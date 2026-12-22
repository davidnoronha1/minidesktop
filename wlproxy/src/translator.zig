//! Pure Wayland message translator (bytes in, bytes out, no I/O).
//!
//! Turns matching xdg_toplevel windows into zwlr_layer_surface_v1 panels by
//! reusing the client's own object IDs (A = xdg_surface -> zwlr_layer_shell_v1,
//! B = xdg_toplevel -> zwlr_layer_surface_v1, D = decoration -> wl_region).
//! Every other object and protocol passes through untouched.

const std = @import("std");
const wire = @import("wire.zig");
const config_mod = @import("config.zig");
const Keyer = @import("keyer.zig").Keyer;

pub const hold_timeout_ms: u64 = 100;
const max_synth_serials: usize = 64;
const synth_serial_base: u32 = 0xF000_0001;
/// Larger than any output; the compositor clips input regions to the surface.
const region_huge: i32 = 1 << 20;
const max_surface_height: u32 = 4096;

const Rect = struct { x: i32, y: i32, w: i32, h: i32 };

/// A datagram on a widget's control socket: `HEIGHT KEYBOARD [X Y WIDTH HEIGHT]`. The
/// rectangle takes input besides the rule's own strip at the top.
const Request = struct {
    height: u32,
    keyboard: bool,
    area: ?Rect = null,

    fn parse(text: []const u8) ?Request {
        var it = std.mem.tokenizeAny(u8, text, " \n");
        var out: Request = .{
            .height = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null,
            .keyboard = std.mem.eql(u8, it.next() orelse return null, "1"),
        };
        var nums: [4]i32 = undefined;
        for (&nums, 0..) |*n, i| {
            const tok = it.next() orelse return if (i == 0) out else null;
            n.* = std.fmt.parseInt(i32, tok, 10) catch return null;
        }
        out.area = .{ .x = nums[0], .y = nums[1], .w = nums[2], .h = nums[3] };
        return out;
    }
};

pub const LogFn = *const fn (ctx: ?*anyopaque, msg: []const u8) void;

pub const Global = struct {
    name: u32,
    version: u32,
};

const WidgetState = struct {
    shell_id: u32, // client's A (xdg_surface -> zwlr_layer_shell_v1)
    surface_id: u32, // client's B (xdg_toplevel -> zwlr_layer_surface_v1)
    wl_surface_id: u32,
    ls_version: u32,
    rule: *const config_mod.Rule,
    ref_count: u8 = 2, // 1 each for A, B and the wl_surface; freed on delete_id when 0
    /// The wl_region standing in for the decoration, reused to hold the input region.
    region_id: ?u32 = null,
    /// Buffer attached since the last commit (0 detaches).
    pending_buffer: ?u32 = null,
    mapped: bool = false,
    /// A frame with a key colour has been seen, so the page has painted.
    painted: bool = false,
    input_region_set: bool = false,
    configured: bool = false,
    last_w: u32 = 0,
    last_h: u32 = 0,
    synth_serials: [max_synth_serials]u32 = @splat(0),
    synth_count: usize = 0,

    fn addSynthSerial(self: *WidgetState, serial: u32) void {
        if (self.synth_count < max_synth_serials) {
            self.synth_serials[self.synth_count] = serial;
            self.synth_count += 1;
        } else {
            // Drop oldest entry when full.
            std.mem.copyForwards(u32, self.synth_serials[0 .. max_synth_serials - 1], self.synth_serials[1..]);
            self.synth_serials[max_synth_serials - 1] = serial;
        }
    }

    fn takeSynthSerial(self: *WidgetState, serial: u32) bool {
        for (self.synth_serials[0..self.synth_count], 0..) |s, i| {
            if (s == serial) {
                if (i + 1 < self.synth_count) {
                    std.mem.copyForwards(u32, self.synth_serials[i .. self.synth_count - 1], self.synth_serials[i + 1 .. self.synth_count]);
                }
                self.synth_count -= 1;
                return true;
            }
        }
        return false;
    }
};

const ObjectInfo = union(enum) {
    wl_registry,
    wl_compositor,
    wl_output,
    wl_seat,
    wl_shm,
    wl_shm_pool,
    wl_buffer,
    wl_surface: *WidgetState, // a widget's surface
    wl_keyboard,
    wl_pointer,
    xdg_wm_base,
    xdg_surface: u32, // backing wl_surface id
    xdg_toplevel,
    xdg_popup,
    decoration_manager,
    layer_shell: *WidgetState, // A
    layer_surface: *WidgetState, // B
    fake_decoration, // D (backed by wl_region)
};

const OutputEntry = struct {
    id: u32,
    name: []u8,
};

const Decision = union(enum) {
    normal,
    widget: *const config_mod.Rule,
};

const HoldState = struct {
    start_ms: u64,
    xdg_surface_id: u32,
    wl_surface_id: u32,
    toplevel_id: ?u32 = null,
    get_xdg_surface_offset: usize = 0,
    get_xdg_surface_len: usize = 0,
    get_toplevel_offset: usize = 0,
    get_toplevel_len: usize = 0,
};

pub const Error = wire.Error || error{OutOfMemory};

pub const Translator = struct {
    alloc: std.mem.Allocator,
    config: *const config_mod.Config,
    log_fn: ?LogFn = null,
    log_ctx: ?*anyopaque = null,

    // Stream reassembly buffers (partial trailing message bytes only).
    c2s_partial: std.ArrayList(u8) = .empty,
    s2c_partial: std.ArrayList(u8) = .empty,

    // Held client messages while deciding whether a new xdg_surface is a widget.
    hold: ?HoldState = null,
    hold_buf: std.ArrayList(u8) = .empty,

    // Tracked globals and objects.
    layer_shell_global: ?Global = null,
    wl_registry_id: ?u32 = null,
    wl_compositor_id: ?u32 = null,
    objects: std.AutoHashMapUnmanaged(u32, ObjectInfo) = .empty,
    outputs: std.ArrayList(OutputEntry) = .empty,

    // Synthetic configure serial generator.
    next_synth_serial: u32 = synth_serial_base,

    /// Only fed when a rule has key colours.
    keyer: Keyer,

    pub fn init(alloc: std.mem.Allocator, config: *const config_mod.Config) Translator {
        return .{
            .alloc = alloc,
            .config = config,
            .keyer = .init(alloc),
        };
    }

    pub fn deinit(self: *Translator) void {
        self.keyer.deinit();
        self.c2s_partial.deinit(self.alloc);
        self.s2c_partial.deinit(self.alloc);
        self.hold_buf.deinit(self.alloc);
        var it = self.objects.valueIterator();
        while (it.next()) |val| {
            self.releaseWidgetRef(val.*);
        }
        self.objects.deinit(self.alloc);
        for (self.outputs.items) |o| {
            self.alloc.free(o.name);
        }
        self.outputs.deinit(self.alloc);
    }

    fn log(self: *const Translator, comptime fmt: []const u8, args: anytype) void {
        const f = self.log_fn orelse return;
        var buf: [256]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
        f(self.log_ctx, s);
    }

    fn releaseWidgetRef(self: *Translator, info: ObjectInfo) void {
        const ws = switch (info) {
            .layer_shell => |w| w,
            .layer_surface => |w| w,
            .wl_surface => |w| w,
            else => return,
        };
        ws.ref_count -= 1;
        if (ws.ref_count == 0) {
            self.alloc.destroy(ws);
        }
    }

    fn putObject(self: *Translator, id: u32, info: ObjectInfo) !void {
        if (self.objects.fetchRemove(id)) |old| {
            self.releaseWidgetRef(old.value);
        }
        try self.objects.put(self.alloc, id, info);
    }

    fn removeObject(self: *Translator, id: u32) void {
        if (self.objects.fetchRemove(id)) |old| {
            if (old.value == .wl_output) {
                self.removeOutputName(id);
            }
            if (self.wl_registry_id == id) self.wl_registry_id = null;
            if (self.wl_compositor_id == id) self.wl_compositor_id = null;
            self.releaseWidgetRef(old.value);
        }
    }

    fn removeOutputName(self: *Translator, id: u32) void {
        var i: usize = 0;
        while (i < self.outputs.items.len) {
            if (self.outputs.items[i].id == id) {
                self.alloc.free(self.outputs.items[i].name);
                _ = self.outputs.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }

    fn setOutputName(self: *Translator, id: u32, name: []const u8) !void {
        for (self.outputs.items) |*o| {
            if (o.id == id) {
                const dup = try self.alloc.dupe(u8, name);
                self.alloc.free(o.name);
                o.name = dup;
                return;
            }
        }
        const dup = try self.alloc.dupe(u8, name);
        errdefer self.alloc.free(dup);
        try self.outputs.append(self.alloc, .{ .id = id, .name = dup });
    }

    fn findOutputId(self: *const Translator, name: ?[]const u8) u32 {
        const want = name orelse return 0;
        for (self.outputs.items) |o| {
            if (std.mem.eql(u8, o.name, want)) return o.id;
        }
        return 0;
    }

    pub fn isHolding(self: *const Translator) bool {
        return self.hold != null;
    }

    pub fn holdBytes(self: *const Translator) usize {
        return self.hold_buf.items.len;
    }

    /// Returns milliseconds remaining until the active hold times out, or null
    /// if not holding. Returns 0 when already expired.
    pub fn holdRemainingMs(self: *const Translator, now_ms: u64) ?u64 {
        const h = self.hold orelse return null;
        if (now_ms >= h.start_ms and now_ms - h.start_ms >= hold_timeout_ms) return 0;
        if (now_ms < h.start_ms) return hold_timeout_ms;
        return hold_timeout_ms - (now_ms - h.start_ms);
    }

    /// Release an active hold as a normal window (used on timeout or client EOF).
    pub fn expireHold(
        self: *Translator,
        now_ms: u64,
        c2s_out: *std.ArrayList(u8),
        s2c_out: *std.ArrayList(u8),
    ) Error!void {
        if (self.hold == null) return;
        self.log("hold timeout/eof -> normal window", .{});
        try self.resolveHold(.normal, now_ms, c2s_out, s2c_out);
    }

    /// Feed raw bytes from client -> server. Translated client requests are
    /// appended to `c2s_out`; any synthetic server events (e.g. decoration
    /// configure, repeated maximize/fullscreen configure) are appended to
    /// `s2c_out`.
    pub fn feedClient(
        self: *Translator,
        data: []const u8,
        now_ms: u64,
        c2s_out: *std.ArrayList(u8),
        s2c_out: *std.ArrayList(u8),
    ) Error!void {
        if (data.len == 0) return;

        // If a hold timed out before new bytes arrived, flush it first.
        if (self.hold) |h| {
            if (now_ms >= h.start_ms and now_ms - h.start_ms >= hold_timeout_ms) {
                try self.resolveHold(.normal, now_ms, c2s_out, s2c_out);
            }
        }

        // Fast path: nothing buffered, process directly from `data`.
        var src: []const u8 = undefined;
        var owned_partial = false;
        if (self.c2s_partial.items.len > 0) {
            try self.c2s_partial.appendSlice(self.alloc, data);
            src = self.c2s_partial.items;
            owned_partial = true;
        } else {
            src = data;
        }

        var off: usize = 0;
        while (src.len - off >= wire.header_size) {
            const hdr = try wire.parseHeader(src[off..]);
            if (src.len - off < hdr.size) break;
            const msg = src[off .. off + hdr.size];
            try self.ingestClientMsg(msg, hdr, now_ms, c2s_out, s2c_out);
            off += hdr.size;
        }

        const tail = src[off..];
        if (owned_partial) {
            if (off > 0) {
                if (tail.len > 0) {
                    std.mem.copyForwards(u8, self.c2s_partial.items[0..tail.len], tail);
                }
                self.c2s_partial.shrinkRetainingCapacity(tail.len);
            }
        } else if (tail.len > 0) {
            try self.c2s_partial.appendSlice(self.alloc, tail);
        }
    }

    /// Feed raw bytes from server -> client. Translated events are appended to
    /// `s2c_out`.
    pub fn feedServer(
        self: *Translator,
        data: []const u8,
        s2c_out: *std.ArrayList(u8),
    ) Error!void {
        if (data.len == 0) return;

        var src: []const u8 = undefined;
        var owned_partial = false;
        if (self.s2c_partial.items.len > 0) {
            try self.s2c_partial.appendSlice(self.alloc, data);
            src = self.s2c_partial.items;
            owned_partial = true;
        } else {
            src = data;
        }

        var off: usize = 0;
        while (src.len - off >= wire.header_size) {
            const hdr = try wire.parseHeader(src[off..]);
            if (src.len - off < hdr.size) break;
            const msg = src[off .. off + hdr.size];
            try self.processServerMsg(msg, hdr, s2c_out);
            off += hdr.size;
        }

        const tail = src[off..];
        if (owned_partial) {
            if (off > 0) {
                if (tail.len > 0) {
                    std.mem.copyForwards(u8, self.s2c_partial.items[0..tail.len], tail);
                }
                self.s2c_partial.shrinkRetainingCapacity(tail.len);
            }
        } else if (tail.len > 0) {
            try self.s2c_partial.appendSlice(self.alloc, tail);
        }
    }

    fn ingestClientMsg(
        self: *Translator,
        msg: []const u8,
        hdr: wire.Header,
        now_ms: u64,
        c2s_out: *std.ArrayList(u8),
        s2c_out: *std.ArrayList(u8),
    ) Error!void {
        if (self.hold != null) {
            const msg_off = self.hold_buf.items.len;
            try self.hold_buf.appendSlice(self.alloc, msg);
            const decision = try self.inspectHeldMsg(msg, hdr, msg_off);
            if (decision) |d| {
                try self.resolveHold(d, now_ms, c2s_out, s2c_out);
            }
            return;
        }

        if (try self.maybeStartHold(msg, hdr, now_ms)) return;
        try self.processClientMsg(msg, hdr, c2s_out, s2c_out);
    }

    fn canConvertWidgets(self: *const Translator) bool {
        return self.config.rules.len > 0 and
            self.layer_shell_global != null and
            self.wl_registry_id != null;
    }

    fn maybeStartHold(self: *Translator, msg: []const u8, hdr: wire.Header, now_ms: u64) Error!bool {
        if (!self.canConvertWidgets()) return false;
        const obj = self.objects.get(hdr.object_id) orelse return false;
        if (obj != .xdg_wm_base or hdr.opcode != wire.xdg_wm_base.req_get_xdg_surface) return false;

        var r = try wire.Reader.init(msg);
        const xdg_surface_id = try r.readU32();
        const wl_surface_id = try r.readU32();

        const off = self.hold_buf.items.len;
        try self.hold_buf.appendSlice(self.alloc, msg);
        self.hold = .{
            .start_ms = now_ms,
            .xdg_surface_id = xdg_surface_id,
            .wl_surface_id = wl_surface_id,
            .get_xdg_surface_offset = off,
            .get_xdg_surface_len = msg.len,
        };
        self.log("hold xdg_surface#{d} (wl_surface#{d})", .{ xdg_surface_id, wl_surface_id });
        return true;
    }

    fn inspectHeldMsg(self: *Translator, msg: []const u8, hdr: wire.Header, msg_off: usize) Error!?Decision {
        var h = &self.hold.?;

        // Track get_toplevel on the held xdg_surface; get_popup resolves to normal.
        if (hdr.object_id == h.xdg_surface_id) {
            if (hdr.opcode == wire.xdg_surface.req_get_toplevel) {
                var r = try wire.Reader.init(msg);
                h.toplevel_id = try r.readU32();
                h.get_toplevel_offset = msg_off;
                h.get_toplevel_len = msg.len;
                return null;
            }
            if (hdr.opcode == wire.xdg_surface.req_get_popup) {
                self.log("xdg_surface#{d} -> normal popup", .{h.xdg_surface_id});
                return .normal;
            }
        }

        // set_app_id decides widget vs normal window.
        if (h.toplevel_id) |tid| {
            if (hdr.object_id == tid and hdr.opcode == wire.xdg_toplevel.req_set_app_id) {
                var r = try wire.Reader.init(msg);
                const app_id = (try r.readString()) orelse "";
                if (self.config.match(app_id)) |rule| {
                    if (self.canConvertWidgets()) {
                        self.log("app_id '{s}' matched -> widget (A={d} B={d})", .{ app_id, h.xdg_surface_id, tid });
                        return .{ .widget = rule };
                    }
                }
                self.log("app_id '{s}' -> normal window", .{app_id});
                return .normal;
            }
        }

        // First commit of that surface releases as normal window.
        if (hdr.object_id == h.wl_surface_id and hdr.opcode == wire.wl_surface.req_commit) {
            self.log("wl_surface#{d} commit before app_id -> normal", .{h.wl_surface_id});
            return .normal;
        }

        // wl_display.sync releases immediately to prevent deadlock.
        if (hdr.object_id == wire.wl_display_id and hdr.opcode == wire.wl_display.req_sync) {
            self.log("wl_display.sync while holding -> normal", .{});
            return .normal;
        }

        return null;
    }

    fn resolveHold(
        self: *Translator,
        decision: Decision,
        now_ms: u64,
        c2s_out: *std.ArrayList(u8),
        s2c_out: *std.ArrayList(u8),
    ) Error!void {
        const h = self.hold.?;
        self.hold = null;

        // Swap out hold_buf so replay can cleanly start a new hold for a
        // subsequent xdg_surface appearing later in the same buffer.
        var saved = self.hold_buf;
        self.hold_buf = .empty;
        defer saved.deinit(self.alloc);

        var skip_a_off: usize = std.math.maxInt(usize);
        var skip_b_off: usize = std.math.maxInt(usize);
        var decided_normal_a: ?u32 = null;

        switch (decision) {
            .widget => |rule| {
                const tid = h.toplevel_id orelse return error.MalformedMessage;
                const ls = self.layer_shell_global orelse return error.MalformedMessage;
                const reg_id = self.wl_registry_id orelse return error.MalformedMessage;
                const ls_ver = @min(ls.version, wire.zwlr_layer_shell_v1.max_version);

                const ws = try self.alloc.create(WidgetState);
                ws.* = .{
                    .shell_id = h.xdg_surface_id,
                    .surface_id = tid,
                    .wl_surface_id = h.wl_surface_id,
                    .ls_version = ls_ver,
                    .rule = rule,
                    .ref_count = 0,
                };
                var owns_ws = true;
                errdefer if (owns_ws) self.alloc.destroy(ws);
                try self.putObject(h.xdg_surface_id, .{ .layer_shell = ws });
                ws.ref_count = 1;
                owns_ws = false;
                try self.putObject(tid, .{ .layer_surface = ws });
                ws.ref_count = 2;
                if (rule.control != null or rule.key_count > 0) {
                    try self.putObject(h.wl_surface_id, .{ .wl_surface = ws });
                    ws.ref_count = 3;
                }

                skip_a_off = h.get_xdg_surface_offset;
                skip_b_off = h.get_toplevel_offset;

                // wl_registry.bind(layer_shell_name, "zwlr_layer_shell_v1", ls_ver, A)
                {
                    const s = try wire.beginMessage(c2s_out, self.alloc, reg_id, wire.wl_registry.req_bind);
                    try wire.writeU32(c2s_out, self.alloc, ls.name);
                    try wire.writeString(c2s_out, self.alloc, wire.zwlr_layer_shell_v1.interface_name);
                    try wire.writeU32(c2s_out, self.alloc, ls_ver);
                    try wire.writeU32(c2s_out, self.alloc, h.xdg_surface_id);
                    wire.endMessage(c2s_out, s);
                }
                // A.get_layer_surface(B, wl_surface, output or null, layer, "md-widget")
                {
                    const out_id = self.findOutputId(rule.output);
                    const s = try wire.beginMessage(c2s_out, self.alloc, h.xdg_surface_id, wire.zwlr_layer_shell_v1.req_get_layer_surface);
                    try wire.writeU32(c2s_out, self.alloc, tid);
                    try wire.writeU32(c2s_out, self.alloc, h.wl_surface_id);
                    try wire.writeU32(c2s_out, self.alloc, out_id);
                    try wire.writeU32(c2s_out, self.alloc, @intFromEnum(rule.layer));
                    try wire.writeString(c2s_out, self.alloc, "md-widget");
                    wire.endMessage(c2s_out, s);
                }
                // B.set_size(width, height)
                {
                    const s = try wire.beginMessage(c2s_out, self.alloc, tid, wire.zwlr_layer_surface_v1.req_set_size);
                    try wire.writeU32(c2s_out, self.alloc, rule.width);
                    try wire.writeU32(c2s_out, self.alloc, rule.height);
                    wire.endMessage(c2s_out, s);
                }
                // B.set_anchor(anchor)
                {
                    const s = try wire.beginMessage(c2s_out, self.alloc, tid, wire.zwlr_layer_surface_v1.req_set_anchor);
                    try wire.writeU32(c2s_out, self.alloc, rule.anchor);
                    wire.endMessage(c2s_out, s);
                }
                // B.set_margin(top, right, bottom, left)
                {
                    const s = try wire.beginMessage(c2s_out, self.alloc, tid, wire.zwlr_layer_surface_v1.req_set_margin);
                    try wire.writeI32(c2s_out, self.alloc, rule.margin_top);
                    try wire.writeI32(c2s_out, self.alloc, rule.margin_right);
                    try wire.writeI32(c2s_out, self.alloc, rule.margin_bottom);
                    try wire.writeI32(c2s_out, self.alloc, rule.margin_left);
                    wire.endMessage(c2s_out, s);
                }
                // B.set_exclusive_zone(zone)
                {
                    const s = try wire.beginMessage(c2s_out, self.alloc, tid, wire.zwlr_layer_surface_v1.req_set_exclusive_zone);
                    try wire.writeI32(c2s_out, self.alloc, rule.exclusive);
                    wire.endMessage(c2s_out, s);
                }
                // B.set_keyboard_interactivity(kb)
                {
                    var kb: u32 = @intFromEnum(rule.keyboard);
                    if (rule.keyboard == .on_demand and ls_ver < 4) {
                        kb = wire.zwlr_layer_surface_v1.kb_none;
                    }
                    const s = try wire.beginMessage(c2s_out, self.alloc, tid, wire.zwlr_layer_surface_v1.req_set_keyboard_interactivity);
                    try wire.writeU32(c2s_out, self.alloc, kb);
                    wire.endMessage(c2s_out, s);
                }
            },
            .normal => {
                decided_normal_a = h.xdg_surface_id;
            },
        }

        // Replay saved messages.
        var off: usize = 0;
        while (off < saved.items.len) {
            const hdr = try wire.parseHeader(saved.items[off..]);
            const msg = saved.items[off .. off + hdr.size];
            if (off == skip_a_off or off == skip_b_off) {
                off += hdr.size;
                continue;
            }
            if (decided_normal_a != null and off == h.get_xdg_surface_offset) {
                // Emit the already-decided normal get_xdg_surface without re-holding.
                try self.processClientMsg(msg, hdr, c2s_out, s2c_out);
                decided_normal_a = null;
            } else {
                try self.ingestClientMsg(msg, hdr, now_ms, c2s_out, s2c_out);
            }
            off += hdr.size;
        }
    }

    fn writeRequest(self: *Translator, out: *std.ArrayList(u8), object: u32, opcode: u16, args: []const u32) Error!void {
        const s = try wire.beginMessage(out, self.alloc, object, opcode);
        for (args) |a| try wire.writeU32(out, self.alloc, a);
        wire.endMessage(out, s);
    }

    fn writeRect(self: *Translator, out: *std.ArrayList(u8), region: u32, opcode: u16, rect: Rect) Error!void {
        try self.writeRequest(out, region, opcode, &.{ @bitCast(rect.x), @bitCast(rect.y), @bitCast(rect.w), @bitCast(rect.h) });
    }

    /// Fill the widget's input region: the rule's strip at the top, plus `area`. The rest of a
    /// grown surface lets clicks through.
    fn writeInputRegion(self: *Translator, ws: *const WidgetState, area: ?Rect, c2s_out: *std.ArrayList(u8)) Error!void {
        const region = ws.region_id orelse return;
        try self.writeRect(c2s_out, region, wire.wl_region.req_subtract, .{ .x = 0, .y = 0, .w = region_huge, .h = region_huge });
        try self.writeRect(c2s_out, region, wire.wl_region.req_add, .{ .x = 0, .y = 0, .w = region_huge, .h = @intCast(@min(ws.rule.height, max_surface_height)) });
        if (area) |a| try self.writeRect(c2s_out, region, wire.wl_region.req_add, a);
    }

    /// Handle a datagram from the control socket, for every controlled widget of this client.
    pub fn control(self: *Translator, text: []const u8, c2s_out: *std.ArrayList(u8)) Error!void {
        const req = Request.parse(text) orelse return;
        var it = self.objects.valueIterator();
        while (it.next()) |info| {
            if (info.* == .layer_surface and info.layer_surface.rule.control != null) {
                try self.applyRequest(info.layer_surface, req, c2s_out);
            }
        }
    }

    fn applyRequest(self: *Translator, ws: *WidgetState, req: Request, c2s_out: *std.ArrayList(u8)) Error!void {
        const height = std.math.clamp(req.height, ws.rule.height, @max(ws.rule.height, max_surface_height));
        const keyboard: u32 = if (req.keyboard and ws.ls_version >= 4)
            wire.zwlr_layer_surface_v1.kb_on_demand
        else
            @intFromEnum(ws.rule.keyboard);
        try self.writeRequest(c2s_out, ws.surface_id, wire.zwlr_layer_surface_v1.req_set_size, &.{ ws.rule.width, height });
        try self.writeRequest(c2s_out, ws.surface_id, wire.zwlr_layer_surface_v1.req_set_keyboard_interactivity, &.{keyboard});
        try self.writeInputRegion(ws, if (height > ws.rule.height) req.area else null, c2s_out);
        if (ws.region_id) |region| {
            try self.writeRequest(c2s_out, ws.wl_surface_id, wire.wl_surface.req_set_input_region, &.{region});
            ws.input_region_set = true;
        }
        // The client may not repaint, so commit now; unless that would apply a half-sent frame.
        if (ws.mapped and ws.pending_buffer == null) {
            try self.writeRequest(c2s_out, ws.wl_surface_id, wire.wl_surface.req_commit, &.{});
        }
        self.log("widget B={d} asked for height {d}, keyboard {d}", .{ ws.surface_id, height, keyboard });
    }

    fn processSurfaceMsg(self: *Translator, ws: *WidgetState, msg: []const u8, hdr: wire.Header, c2s_out: *std.ArrayList(u8)) Error!void {
        const keyed = ws.rule.key_count > 0;
        switch (hdr.opcode) {
            wire.wl_surface.req_attach => {
                var r = try wire.Reader.init(msg);
                ws.pending_buffer = try r.readU32();
            },
            // Chromium declares the whole window opaque, which keyed pixels aren't.
            wire.wl_surface.req_set_opaque_region => if (keyed) return,
            wire.wl_surface.req_set_input_region => if (ws.rule.control != null) {
                if (ws.region_id) |region| {
                    try self.writeRequest(c2s_out, hdr.object_id, hdr.opcode, &.{region});
                    ws.input_region_set = true;
                    return;
                }
            },
            wire.wl_surface.req_commit => {
                if (ws.pending_buffer) |buffer| {
                    if (buffer != 0) {
                        if (keyed) {
                            // Until the page has painted, the window is Chromium's blank white.
                            if (self.keyer.apply(buffer, ws.rule.keys())) {
                                ws.painted = true;
                            } else if (!ws.painted) {
                                self.keyer.clear(buffer);
                            }
                            // Also undoes an opaque region set before this was known to be a widget.
                            if (!ws.mapped) try self.writeRequest(c2s_out, hdr.object_id, wire.wl_surface.req_set_opaque_region, &.{0});
                        }
                        if (ws.rule.control != null and !ws.input_region_set) {
                            if (ws.region_id) |region| {
                                try self.writeRequest(c2s_out, hdr.object_id, wire.wl_surface.req_set_input_region, &.{region});
                                ws.input_region_set = true;
                            }
                        }
                    }
                    ws.mapped = buffer != 0;
                    ws.pending_buffer = null;
                }
            },
            else => {},
        }
        try c2s_out.appendSlice(self.alloc, msg);
    }

    /// Follow the shm objects, to know the memory behind a widget's buffers.
    fn trackShm(self: *Translator, obj: ObjectInfo, msg: []const u8, hdr: wire.Header) Error!void {
        var r = try wire.Reader.init(msg);
        switch (obj) {
            .wl_shm => if (hdr.opcode == wire.wl_shm.req_create_pool) {
                const id = try r.readU32();
                const size = try r.readU32();
                try self.putObject(id, .wl_shm_pool);
                try self.keyer.createPool(id, size);
            },
            .wl_shm_pool => switch (hdr.opcode) {
                wire.wl_shm_pool.req_create_buffer => {
                    var v: [6]u32 = undefined;
                    for (&v) |*x| x.* = try r.readU32();
                    try self.putObject(v[0], .wl_buffer);
                    try self.keyer.createBuffer(v[0], hdr.object_id, v[1], v[2], v[3], v[4], v[5]);
                },
                wire.wl_shm_pool.req_destroy => self.keyer.destroyPool(hdr.object_id),
                wire.wl_shm_pool.req_resize => self.keyer.resizePool(hdr.object_id, try r.readU32()),
                else => {},
            },
            .wl_buffer => if (hdr.opcode == wire.wl_buffer.req_destroy) self.keyer.destroyBuffer(hdr.object_id),
            else => unreachable,
        }
    }

    fn emitSynthConfigure(self: *Translator, ws: *WidgetState, s2c_out: *std.ArrayList(u8)) Error!void {
        if (!ws.configured) return;
        const serial = self.next_synth_serial;
        self.next_synth_serial +%= 1;
        if (self.next_synth_serial < synth_serial_base) self.next_synth_serial = synth_serial_base;
        ws.addSynthSerial(serial);
        try self.emitToplevelAndSurfaceConfigure(ws, serial, ws.last_w, ws.last_h, s2c_out);
        self.log("synth configure widget B={d} serial={d} {d}x{d}", .{ ws.surface_id, serial, ws.last_w, ws.last_h });
    }

    fn emitToplevelAndSurfaceConfigure(
        self: *Translator,
        ws: *const WidgetState,
        serial: u32,
        w: u32,
        h: u32,
        s2c_out: *std.ArrayList(u8),
    ) Error!void {
        const states = [_]u32{
            wire.xdg_toplevel.state_activated,
            wire.xdg_toplevel.state_tiled_left,
            wire.xdg_toplevel.state_tiled_right,
            wire.xdg_toplevel.state_tiled_top,
            wire.xdg_toplevel.state_tiled_bottom,
        };
        {
            const s = try wire.beginMessage(s2c_out, self.alloc, ws.surface_id, wire.xdg_toplevel.ev_configure);
            try wire.writeI32(s2c_out, self.alloc, @intCast(w));
            try wire.writeI32(s2c_out, self.alloc, @intCast(h));
            try wire.writeArrayU32(s2c_out, self.alloc, &states);
            wire.endMessage(s2c_out, s);
        }
        {
            const s = try wire.beginMessage(s2c_out, self.alloc, ws.shell_id, wire.xdg_surface.ev_configure);
            try wire.writeU32(s2c_out, self.alloc, serial);
            wire.endMessage(s2c_out, s);
        }
    }

    fn processClientMsg(
        self: *Translator,
        msg: []const u8,
        hdr: wire.Header,
        c2s_out: *std.ArrayList(u8),
        s2c_out: *std.ArrayList(u8),
    ) Error!void {
        // Track wl_display.get_registry.
        if (hdr.object_id == wire.wl_display_id and hdr.opcode == wire.wl_display.req_get_registry) {
            var r = try wire.Reader.init(msg);
            const reg_id = try r.readU32();
            self.wl_registry_id = reg_id;
            try self.putObject(reg_id, .wl_registry);
            try c2s_out.appendSlice(self.alloc, msg);
            return;
        }

        const obj = self.objects.get(hdr.object_id) orelse {
            try c2s_out.appendSlice(self.alloc, msg);
            return;
        };

        switch (obj) {
            .wl_registry => {
                if (hdr.opcode == wire.wl_registry.req_bind) {
                    var r = try wire.Reader.init(msg);
                    _ = try r.readU32(); // global name
                    const iface = (try r.readString()) orelse "";
                    _ = try r.readU32(); // version
                    const new_id = try r.readU32();
                    if (std.mem.eql(u8, iface, "wl_compositor")) {
                        self.wl_compositor_id = new_id;
                        try self.putObject(new_id, .wl_compositor);
                    } else if (std.mem.eql(u8, iface, "xdg_wm_base")) {
                        try self.putObject(new_id, .xdg_wm_base);
                    } else if (std.mem.eql(u8, iface, "zxdg_decoration_manager_v1")) {
                        try self.putObject(new_id, .decoration_manager);
                    } else if (std.mem.eql(u8, iface, "wl_output")) {
                        try self.putObject(new_id, .wl_output);
                    } else if (std.mem.eql(u8, iface, "wl_seat")) {
                        try self.putObject(new_id, .wl_seat);
                    } else if (std.mem.eql(u8, iface, "wl_shm") and self.config.hasKeys()) {
                        try self.putObject(new_id, .wl_shm);
                    }
                }
                try c2s_out.appendSlice(self.alloc, msg);
            },
            .wl_seat => {
                if (hdr.opcode == wire.wl_seat.req_get_pointer) {
                    var r = try wire.Reader.init(msg);
                    const id = try r.readU32();
                    try self.putObject(id, .wl_pointer);
                } else if (hdr.opcode == wire.wl_seat.req_get_keyboard) {
                    var r = try wire.Reader.init(msg);
                    const id = try r.readU32();
                    try self.putObject(id, .wl_keyboard);
                }
                try c2s_out.appendSlice(self.alloc, msg);
            },
            .wl_shm, .wl_shm_pool, .wl_buffer => {
                try self.trackShm(obj, msg, hdr);
                try c2s_out.appendSlice(self.alloc, msg);
            },
            .wl_surface => |ws| try self.processSurfaceMsg(ws, msg, hdr, c2s_out),
            .wl_compositor, .wl_output, .wl_keyboard, .wl_pointer => {
                try c2s_out.appendSlice(self.alloc, msg);
            },
            .xdg_popup => {
                if (self.log_fn != null) {
                    switch (hdr.opcode) {
                        wire.xdg_popup.req_destroy => {
                            self.log("xdg_popup#{d}.destroy()", .{hdr.object_id});
                        },
                        wire.xdg_popup.req_grab => {
                            var r = try wire.Reader.init(msg);
                            const seat = try r.readU32();
                            const serial = try r.readU32();
                            self.log("xdg_popup#{d}.grab(seat={d}, serial={d})", .{ hdr.object_id, seat, serial });
                        },
                        wire.xdg_popup.req_reposition => {
                            var r = try wire.Reader.init(msg);
                            const pos = try r.readU32();
                            const token = try r.readU32();
                            self.log("xdg_popup#{d}.reposition(pos={d}, token={d})", .{ hdr.object_id, pos, token });
                        },
                        else => {},
                    }
                }
                try c2s_out.appendSlice(self.alloc, msg);
            },
            .xdg_wm_base => {
                if (hdr.opcode == wire.xdg_wm_base.req_get_xdg_surface) {
                    var r = try wire.Reader.init(msg);
                    const id = try r.readU32();
                    const surf = try r.readU32();
                    try self.putObject(id, .{ .xdg_surface = surf });
                }
                try c2s_out.appendSlice(self.alloc, msg);
            },
            .xdg_surface => |wl_surf| {
                if (hdr.opcode == wire.xdg_surface.req_get_toplevel) {
                    var r = try wire.Reader.init(msg);
                    const id = try r.readU32();
                    try self.putObject(id, .xdg_toplevel);
                    try c2s_out.appendSlice(self.alloc, msg);
                } else if (hdr.opcode == wire.xdg_surface.req_get_popup) {
                    var r = try wire.Reader.init(msg);
                    const popup_id = try r.readU32();
                    const parent_id = try r.readU32();
                    const positioner_id = try r.readU32();
                    try self.putObject(popup_id, .xdg_popup);
                    if (parent_id != 0) {
                        if (self.objects.get(parent_id)) |pobj| {
                            if (pobj == .layer_shell) {
                                const ws = pobj.layer_shell;
                                // Rewrite parent to null, then attach popup to layer_surface B.
                                const s1 = try wire.beginMessage(c2s_out, self.alloc, hdr.object_id, wire.xdg_surface.req_get_popup);
                                try wire.writeU32(c2s_out, self.alloc, popup_id);
                                try wire.writeU32(c2s_out, self.alloc, 0);
                                try wire.writeU32(c2s_out, self.alloc, positioner_id);
                                wire.endMessage(c2s_out, s1);

                                const s2 = try wire.beginMessage(c2s_out, self.alloc, ws.surface_id, wire.zwlr_layer_surface_v1.req_get_popup);
                                try wire.writeU32(c2s_out, self.alloc, popup_id);
                                wire.endMessage(c2s_out, s2);
                                self.log("xdg_surface#{d}.get_popup(popup#{d}, parent=A#{d}, pos={d}) -> parent=0, B#{d}.get_popup({d})", .{ hdr.object_id, popup_id, parent_id, positioner_id, ws.surface_id, popup_id });
                                return;
                            }
                        }
                    }
                    self.log("xdg_surface#{d}.get_popup(popup#{d}, parent={d}, pos={d})", .{ hdr.object_id, popup_id, parent_id, positioner_id });
                    try c2s_out.appendSlice(self.alloc, msg);
                } else {
                    _ = wl_surf;
                    try c2s_out.appendSlice(self.alloc, msg);
                }
            },
            .xdg_toplevel => {
                if (hdr.opcode == wire.xdg_toplevel.req_set_parent) {
                    var r = try wire.Reader.init(msg);
                    const parent_id = try r.readU32();
                    if (parent_id != 0) {
                        if (self.objects.get(parent_id)) |pobj| {
                            if (pobj == .layer_surface) {
                                const s = try wire.beginMessage(c2s_out, self.alloc, hdr.object_id, wire.xdg_toplevel.req_set_parent);
                                try wire.writeU32(c2s_out, self.alloc, 0);
                                wire.endMessage(c2s_out, s);
                                self.log("toplevel#{d} set_parent(widget {d}) -> null", .{ hdr.object_id, parent_id });
                                return;
                            }
                        }
                    }
                }
                try c2s_out.appendSlice(self.alloc, msg);
            },
            .decoration_manager => {
                if (hdr.opcode == wire.zxdg_decoration_manager_v1.req_get_toplevel_decoration) {
                    var r = try wire.Reader.init(msg);
                    const dec_id = try r.readU32();
                    const toplevel_id = try r.readU32();
                    if (self.objects.get(toplevel_id)) |tobj| {
                        if (tobj == .layer_surface) {
                            const comp_id = self.wl_compositor_id orelse return error.MalformedMessage;
                            const ws = tobj.layer_surface;
                            try self.putObject(dec_id, .fake_decoration);
                            // Create a harmless wl_region with ID D to keep ID numbering intact.
                            const s1 = try wire.beginMessage(c2s_out, self.alloc, comp_id, wire.wl_compositor.req_create_region);
                            try wire.writeU32(c2s_out, self.alloc, dec_id);
                            wire.endMessage(c2s_out, s1);
                            if (ws.rule.control != null) {
                                ws.region_id = dec_id;
                                try self.writeInputRegion(ws, null, c2s_out);
                            }
                            // Reply with server-side decorations.
                            const s2 = try wire.beginMessage(s2c_out, self.alloc, dec_id, wire.zxdg_toplevel_decoration_v1.ev_configure);
                            try wire.writeU32(s2c_out, self.alloc, wire.zxdg_toplevel_decoration_v1.mode_server_side);
                            wire.endMessage(s2c_out, s2);
                            self.log("decoration#{d} for widget B={d} -> wl_region + SSD", .{ dec_id, toplevel_id });
                            return;
                        }
                    }
                }
                try c2s_out.appendSlice(self.alloc, msg);
            },
            .layer_shell => |ws| {
                switch (hdr.opcode) {
                    wire.xdg_surface.req_destroy => {
                        if (ws.ls_version >= 3) {
                            const s = try wire.beginMessage(c2s_out, self.alloc, hdr.object_id, wire.zwlr_layer_shell_v1.req_destroy);
                            wire.endMessage(c2s_out, s);
                        }
                    },
                    wire.xdg_surface.req_get_toplevel => {
                        // Already consumed during widget creation.
                    },
                    wire.xdg_surface.req_get_popup => {
                        // Invalid on an xdg_surface that already has toplevel role; drop.
                    },
                    wire.xdg_surface.req_set_window_geometry => {
                        // Configured size is authoritative; forwarding set_window_geometry
                        // would let the client resize the panel, which can loop with the compositor.
                        if (self.log_fn != null) {
                            var r = try wire.Reader.init(msg);
                            const x = try r.readI32();
                            const y = try r.readI32();
                            const w = try r.readI32();
                            const h = try r.readI32();
                            self.log("widget B={d} dropped set_window_geometry({d}, {d}, {d}, {d})", .{ ws.surface_id, x, y, w, h });
                        }
                    },
                    wire.xdg_surface.req_ack_configure => {
                        var r = try wire.Reader.init(msg);
                        const serial = try r.readU32();
                        if (ws.takeSynthSerial(serial)) {
                            self.log("swallowed synth ack_configure serial={d}", .{serial});
                            return;
                        }
                        const s = try wire.beginMessage(c2s_out, self.alloc, ws.surface_id, wire.zwlr_layer_surface_v1.req_ack_configure);
                        try wire.writeU32(c2s_out, self.alloc, serial);
                        wire.endMessage(c2s_out, s);
                    },
                    else => {
                        // Unknown future xdg_surface request; drop to avoid protocol error.
                    },
                }
            },
            .layer_surface => |ws| {
                switch (hdr.opcode) {
                    wire.xdg_toplevel.req_destroy => {
                        const s = try wire.beginMessage(c2s_out, self.alloc, hdr.object_id, wire.zwlr_layer_surface_v1.req_destroy);
                        wire.endMessage(c2s_out, s);
                    },
                    wire.xdg_toplevel.req_set_maximized,
                    wire.xdg_toplevel.req_unset_maximized,
                    wire.xdg_toplevel.req_set_fullscreen,
                    wire.xdg_toplevel.req_unset_fullscreen,
                    => {
                        if (self.log_fn != null) {
                            const req_name = switch (hdr.opcode) {
                                wire.xdg_toplevel.req_set_maximized => "set_maximized",
                                wire.xdg_toplevel.req_unset_maximized => "unset_maximized",
                                wire.xdg_toplevel.req_set_fullscreen => "set_fullscreen",
                                wire.xdg_toplevel.req_unset_fullscreen => "unset_fullscreen",
                                else => "state",
                            };
                            self.log("widget B={d} {s} -> synth configure", .{ ws.surface_id, req_name });
                        }
                        try self.emitSynthConfigure(ws, s2c_out);
                    },
                    wire.xdg_toplevel.req_set_parent,
                    wire.xdg_toplevel.req_set_title,
                    wire.xdg_toplevel.req_set_app_id,
                    wire.xdg_toplevel.req_show_window_menu,
                    wire.xdg_toplevel.req_move,
                    wire.xdg_toplevel.req_resize,
                    wire.xdg_toplevel.req_set_max_size,
                    wire.xdg_toplevel.req_set_min_size,
                    wire.xdg_toplevel.req_set_minimized,
                    => {
                        // Dropped for layer surfaces.
                    },
                    else => {},
                }
            },
            .fake_decoration => {
                switch (hdr.opcode) {
                    wire.zxdg_toplevel_decoration_v1.req_destroy => {
                        const s = try wire.beginMessage(c2s_out, self.alloc, hdr.object_id, wire.wl_region.req_destroy);
                        wire.endMessage(c2s_out, s);
                        var it = self.objects.valueIterator();
                        while (it.next()) |info| {
                            if (info.* == .layer_surface and info.layer_surface.region_id == hdr.object_id) {
                                info.layer_surface.region_id = null;
                            }
                        }
                    },
                    wire.zxdg_toplevel_decoration_v1.req_set_mode,
                    wire.zxdg_toplevel_decoration_v1.req_unset_mode,
                    => {
                        // Dropped.
                    },
                    else => {},
                }
            },
        }
    }

    fn processServerMsg(
        self: *Translator,
        msg: []const u8,
        hdr: wire.Header,
        s2c_out: *std.ArrayList(u8),
    ) Error!void {
        // wl_display.delete_id
        if (hdr.object_id == wire.wl_display_id and hdr.opcode == wire.wl_display.ev_delete_id) {
            var r = try wire.Reader.init(msg);
            const id = try r.readU32();
            if (self.log_fn != null) {
                if (self.objects.get(id)) |o| {
                    switch (o) {
                        .xdg_popup, .layer_shell, .layer_surface, .fake_decoration => {
                            self.log("delete_id({d}) [{s}]", .{ id, @tagName(o) });
                        },
                        else => {},
                    }
                }
            }
            self.removeObject(id);
            try s2c_out.appendSlice(self.alloc, msg);
            return;
        }

        const obj = self.objects.get(hdr.object_id) orelse {
            try s2c_out.appendSlice(self.alloc, msg);
            return;
        };

        switch (obj) {
            .wl_registry => {
                if (hdr.opcode == wire.wl_registry.ev_global) {
                    var r = try wire.Reader.init(msg);
                    const name = try r.readU32();
                    const iface = (try r.readString()) orelse "";
                    const version = try r.readU32();
                    if (std.mem.eql(u8, iface, wire.zwlr_layer_shell_v1.interface_name)) {
                        self.layer_shell_global = .{ .name = name, .version = version };
                        self.log("saw {s} global name={d} version={d}", .{ iface, name, version });
                    }
                } else if (hdr.opcode == wire.wl_registry.ev_global_remove) {
                    var r = try wire.Reader.init(msg);
                    const name = try r.readU32();
                    if (self.layer_shell_global) |g| {
                        if (g.name == name) self.layer_shell_global = null;
                    }
                }
                try s2c_out.appendSlice(self.alloc, msg);
            },
            .wl_output => {
                if (hdr.opcode == wire.wl_output.ev_name) {
                    var r = try wire.Reader.init(msg);
                    if (try r.readString()) |name| {
                        try self.setOutputName(hdr.object_id, name);
                    }
                }
                try s2c_out.appendSlice(self.alloc, msg);
            },
            .layer_surface => |ws| {
                switch (hdr.opcode) {
                    wire.zwlr_layer_surface_v1.ev_configure => {
                        var r = try wire.Reader.init(msg);
                        const serial = try r.readU32();
                        const w = try r.readU32();
                        const h = try r.readU32();
                        ws.configured = true;
                        ws.last_w = w;
                        ws.last_h = h;
                        self.log("layer_surface#{d} configure serial={d} {d}x{d}", .{ hdr.object_id, serial, w, h });
                        try self.emitToplevelAndSurfaceConfigure(ws, serial, w, h, s2c_out);
                    },
                    wire.zwlr_layer_surface_v1.ev_closed => {
                        const s = try wire.beginMessage(s2c_out, self.alloc, ws.surface_id, wire.xdg_toplevel.ev_close);
                        wire.endMessage(s2c_out, s);
                        self.log("layer_surface#{d} closed -> xdg_toplevel.close", .{hdr.object_id});
                    },
                    else => {},
                }
            },
            .xdg_popup => {
                if (self.log_fn != null) {
                    switch (hdr.opcode) {
                        wire.xdg_popup.ev_configure => {
                            var r = try wire.Reader.init(msg);
                            const x = try r.readI32();
                            const y = try r.readI32();
                            const w = try r.readI32();
                            const h = try r.readI32();
                            self.log("xdg_popup#{d}.configure({d}, {d}, {d}, {d})", .{ hdr.object_id, x, y, w, h });
                        },
                        wire.xdg_popup.ev_popup_done => {
                            self.log("xdg_popup#{d}.popup_done()", .{hdr.object_id});
                        },
                        wire.xdg_popup.ev_repositioned => {
                            var r = try wire.Reader.init(msg);
                            const token = try r.readU32();
                            self.log("xdg_popup#{d}.repositioned(token={d})", .{ hdr.object_id, token });
                        },
                        else => {},
                    }
                }
                try s2c_out.appendSlice(self.alloc, msg);
            },
            .wl_keyboard => {
                if (self.log_fn != null) {
                    switch (hdr.opcode) {
                        wire.wl_keyboard.ev_enter => {
                            var r = try wire.Reader.init(msg);
                            const serial = try r.readU32();
                            const surf = try r.readU32();
                            self.log("wl_keyboard.enter(serial={d}, wl_surface#{d})", .{ serial, surf });
                        },
                        wire.wl_keyboard.ev_leave => {
                            var r = try wire.Reader.init(msg);
                            const serial = try r.readU32();
                            const surf = try r.readU32();
                            self.log("wl_keyboard.leave(serial={d}, wl_surface#{d})", .{ serial, surf });
                        },
                        else => {},
                    }
                }
                try s2c_out.appendSlice(self.alloc, msg);
            },
            .wl_pointer => {
                if (self.log_fn != null) {
                    switch (hdr.opcode) {
                        wire.wl_pointer.ev_enter => {
                            var r = try wire.Reader.init(msg);
                            const serial = try r.readU32();
                            const surf = try r.readU32();
                            self.log("wl_pointer.enter(serial={d}, wl_surface#{d})", .{ serial, surf });
                        },
                        wire.wl_pointer.ev_leave => {
                            var r = try wire.Reader.init(msg);
                            const serial = try r.readU32();
                            const surf = try r.readU32();
                            self.log("wl_pointer.leave(serial={d}, wl_surface#{d})", .{ serial, surf });
                        },
                        wire.wl_pointer.ev_button => {
                            var r = try wire.Reader.init(msg);
                            const serial = try r.readU32();
                            const time = try r.readU32();
                            const btn = try r.readU32();
                            const state = try r.readU32();
                            self.log("wl_pointer.button(serial={d}, time={d}, btn=0x{x}, state={d})", .{ serial, time, btn, state });
                        },
                        else => {},
                    }
                }
                try s2c_out.appendSlice(self.alloc, msg);
            },
            else => {
                try s2c_out.appendSlice(self.alloc, msg);
            },
        }
    }
};
