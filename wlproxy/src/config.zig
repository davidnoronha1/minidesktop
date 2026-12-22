//! Simple line-based widget configuration parser.
//!
//! Format (one widget per line):
//!   APP_ID key=value ...
//!
//! APP_ID may end in '*' for a prefix match. Blank lines and '#' comments are
//! ignored. Keys:
//!   layer=background|bottom|top|overlay
//!   anchor=top,bottom,left,right
//!   size=WxH
//!   margin=T,R,B,L
//!   exclusive=N
//!   keyboard=none|on-demand|exclusive
//!   output=NAME
//!   control=PATH         datagrams sent to this socket set height, keyboard and input area
//!   key=RRGGBB:RRGGBBAA  show pixels of the first (opaque) colour as the second; repeatable

const std = @import("std");
const wire = @import("wire.zig");

pub const Layer = enum(u32) {
    background = wire.zwlr_layer_shell_v1.layer_background,
    bottom = wire.zwlr_layer_shell_v1.layer_bottom,
    top = wire.zwlr_layer_shell_v1.layer_top,
    overlay = wire.zwlr_layer_shell_v1.layer_overlay,
};

pub const Keyboard = enum(u32) {
    none = wire.zwlr_layer_surface_v1.kb_none,
    exclusive = wire.zwlr_layer_surface_v1.kb_exclusive,
    on_demand = wire.zwlr_layer_surface_v1.kb_on_demand,
};

pub const max_keys = 4;

/// One key colour, as little-endian ARGB8888 words; `to` has premultiplied alpha.
pub const Key = struct { from: u32, to: u32 };

fn parseKey(val: []const u8) !Key {
    if (val.len != 15 or val[6] != ':') return error.InvalidKey;
    const from = try std.fmt.parseInt(u24, val[0..6], 16);
    const to = try std.fmt.parseInt(u32, val[7..], 16);
    const a = to & 0xff;
    var out: u32 = a << 24;
    for ([_]u5{ 0, 8, 16 }) |shift| {
        const channel = (to >> (shift + 8)) & 0xff;
        out |= ((channel * a + 127) / 255) << shift;
    }
    return .{ .from = 0xff00_0000 | @as(u32, from), .to = out };
}

pub const Rule = struct {
    pattern: []const u8,
    is_prefix: bool,
    layer: Layer = .top,
    anchor: u32 = wire.zwlr_layer_surface_v1.anchor_top | wire.zwlr_layer_surface_v1.anchor_right,
    width: u32 = 400,
    height: u32 = 300,
    margin_top: i32 = 0,
    margin_right: i32 = 0,
    margin_bottom: i32 = 0,
    margin_left: i32 = 0,
    exclusive: i32 = 0,
    keyboard: Keyboard = .none,
    output: ?[]const u8 = null,
    /// Path of the datagram socket that resizes this widget (see translator.Request).
    control: ?[]const u8 = null,
    key_buf: [max_keys]Key = undefined,
    key_count: usize = 0,

    pub fn keys(self: *const Rule) []const Key {
        return self.key_buf[0..self.key_count];
    }

    pub fn matches(self: *const Rule, app_id: []const u8) bool {
        if (self.is_prefix) {
            return std.mem.startsWith(u8, app_id, self.pattern);
        }
        return std.mem.eql(u8, app_id, self.pattern);
    }

    pub fn stretchedX(self: *const Rule) bool {
        const both = wire.zwlr_layer_surface_v1.anchor_left | wire.zwlr_layer_surface_v1.anchor_right;
        return (self.anchor & both) == both;
    }

    pub fn stretchedY(self: *const Rule) bool {
        const both = wire.zwlr_layer_surface_v1.anchor_top | wire.zwlr_layer_surface_v1.anchor_bottom;
        return (self.anchor & both) == both;
    }
};

pub const Config = struct {
    rules: []Rule,
    arena: std.heap.ArenaAllocator,

    pub fn empty(alloc: std.mem.Allocator) Config {
        return .{
            .rules = &.{},
            .arena = std.heap.ArenaAllocator.init(alloc),
        };
    }

    pub fn deinit(self: *Config) void {
        self.arena.deinit();
    }

    pub fn hasKeys(self: *const Config) bool {
        for (self.rules) |r| {
            if (r.key_count > 0) return true;
        }
        return false;
    }

    /// The control socket to create. All rules that have one share it.
    pub fn controlPath(self: *const Config) ?[]const u8 {
        for (self.rules) |r| {
            if (r.control) |path| return path;
        }
        return null;
    }

    pub fn match(self: *const Config, app_id: []const u8) ?*const Rule {
        for (self.rules) |*r| {
            if (r.matches(app_id)) return r;
        }
        return null;
    }

    pub fn parse(alloc: std.mem.Allocator, text: []const u8) !Config {
        return parseWithError(alloc, text, null);
    }

    pub const ErrBuf = struct {
        buf: [256]u8 = @splat(0),
        len: usize = 0,

        pub fn slice(self: *const ErrBuf) []const u8 {
            return self.buf[0..self.len];
        }

        fn set(self: *ErrBuf, comptime fmt: []const u8, args: anytype) void {
            const s = std.fmt.bufPrint(&self.buf, fmt, args) catch return;
            self.len = s.len;
        }
    };

    pub fn parseWithError(alloc: std.mem.Allocator, text: []const u8, err_out: ?*ErrBuf) !Config {
        var arena = std.heap.ArenaAllocator.init(alloc);
        errdefer arena.deinit();
        const aa = arena.allocator();

        var list: std.ArrayList(Rule) = .empty;
        var lines = std.mem.splitScalar(u8, text, '\n');
        var line_no: usize = 0;
        while (lines.next()) |raw_line| {
            line_no += 1;
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;

            var toks = std.mem.tokenizeAny(u8, line, " \t\r");
            const app_tok = toks.next() orelse continue;

            var is_prefix = false;
            var pat = app_tok;
            if (std.mem.endsWith(u8, pat, "*")) {
                is_prefix = true;
                pat = pat[0 .. pat.len - 1];
            }
            var rule = Rule{
                .pattern = try aa.dupe(u8, pat),
                .is_prefix = is_prefix,
            };

            while (toks.next()) |kv| {
                const eq = std.mem.indexOfScalar(u8, kv, '=') orelse {
                    if (err_out) |eb| eb.set("line {d}: expected key=value, got '{s}'", .{ line_no, kv });
                    return error.InvalidConfig;
                };
                const key = kv[0..eq];
                const val = kv[eq + 1 ..];

                if (std.mem.eql(u8, key, "layer")) {
                    if (std.mem.eql(u8, val, "background")) {
                        rule.layer = .background;
                    } else if (std.mem.eql(u8, val, "bottom")) {
                        rule.layer = .bottom;
                    } else if (std.mem.eql(u8, val, "top")) {
                        rule.layer = .top;
                    } else if (std.mem.eql(u8, val, "overlay")) {
                        rule.layer = .overlay;
                    } else {
                        if (err_out) |eb| eb.set("line {d}: invalid layer '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    }
                } else if (std.mem.eql(u8, key, "anchor")) {
                    if (val.len == 0) {
                        if (err_out) |eb| eb.set("line {d}: anchor cannot be empty", .{line_no});
                        return error.InvalidConfig;
                    }
                    var mask: u32 = 0;
                    var parts = std.mem.splitScalar(u8, val, ',');
                    while (parts.next()) |p| {
                        if (std.mem.eql(u8, p, "top")) {
                            mask |= wire.zwlr_layer_surface_v1.anchor_top;
                        } else if (std.mem.eql(u8, p, "bottom")) {
                            mask |= wire.zwlr_layer_surface_v1.anchor_bottom;
                        } else if (std.mem.eql(u8, p, "left")) {
                            mask |= wire.zwlr_layer_surface_v1.anchor_left;
                        } else if (std.mem.eql(u8, p, "right")) {
                            mask |= wire.zwlr_layer_surface_v1.anchor_right;
                        } else {
                            if (err_out) |eb| eb.set("line {d}: invalid anchor '{s}'", .{ line_no, p });
                            return error.InvalidConfig;
                        }
                    }
                    rule.anchor = mask;
                } else if (std.mem.eql(u8, key, "size")) {
                    const sep = std.mem.indexOfAny(u8, val, "xX") orelse {
                        if (err_out) |eb| eb.set("line {d}: invalid size '{s}' (expected WxH)", .{ line_no, val });
                        return error.InvalidConfig;
                    };
                    rule.width = std.fmt.parseInt(u32, val[0..sep], 10) catch {
                        if (err_out) |eb| eb.set("line {d}: invalid size width in '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    };
                    rule.height = std.fmt.parseInt(u32, val[sep + 1 ..], 10) catch {
                        if (err_out) |eb| eb.set("line {d}: invalid size height in '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    };
                } else if (std.mem.eql(u8, key, "margin")) {
                    var parts = std.mem.splitScalar(u8, val, ',');
                    const t = parts.next() orelse {
                        if (err_out) |eb| eb.set("line {d}: invalid margin '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    };
                    const r = parts.next() orelse {
                        if (err_out) |eb| eb.set("line {d}: invalid margin '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    };
                    const b = parts.next() orelse {
                        if (err_out) |eb| eb.set("line {d}: invalid margin '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    };
                    const l = parts.next() orelse {
                        if (err_out) |eb| eb.set("line {d}: invalid margin '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    };
                    if (parts.next() != null) {
                        if (err_out) |eb| eb.set("line {d}: invalid margin '{s}' (expected T,R,B,L)", .{ line_no, val });
                        return error.InvalidConfig;
                    }
                    rule.margin_top = std.fmt.parseInt(i32, t, 10) catch {
                        if (err_out) |eb| eb.set("line {d}: invalid margin top '{s}'", .{ line_no, t });
                        return error.InvalidConfig;
                    };
                    rule.margin_right = std.fmt.parseInt(i32, r, 10) catch {
                        if (err_out) |eb| eb.set("line {d}: invalid margin right '{s}'", .{ line_no, r });
                        return error.InvalidConfig;
                    };
                    rule.margin_bottom = std.fmt.parseInt(i32, b, 10) catch {
                        if (err_out) |eb| eb.set("line {d}: invalid margin bottom '{s}'", .{ line_no, b });
                        return error.InvalidConfig;
                    };
                    rule.margin_left = std.fmt.parseInt(i32, l, 10) catch {
                        if (err_out) |eb| eb.set("line {d}: invalid margin left '{s}'", .{ line_no, l });
                        return error.InvalidConfig;
                    };
                } else if (std.mem.eql(u8, key, "exclusive")) {
                    rule.exclusive = std.fmt.parseInt(i32, val, 10) catch {
                        if (err_out) |eb| eb.set("line {d}: invalid exclusive '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    };
                } else if (std.mem.eql(u8, key, "keyboard")) {
                    if (std.mem.eql(u8, val, "none")) {
                        rule.keyboard = .none;
                    } else if (std.mem.eql(u8, val, "on-demand")) {
                        rule.keyboard = .on_demand;
                    } else if (std.mem.eql(u8, val, "exclusive")) {
                        rule.keyboard = .exclusive;
                    } else {
                        if (err_out) |eb| eb.set("line {d}: invalid keyboard '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    }
                } else if (std.mem.eql(u8, key, "output")) {
                    if (val.len == 0) {
                        if (err_out) |eb| eb.set("line {d}: output cannot be empty", .{line_no});
                        return error.InvalidConfig;
                    }
                    rule.output = try aa.dupe(u8, val);
                } else if (std.mem.eql(u8, key, "control")) {
                    if (val.len == 0) {
                        if (err_out) |eb| eb.set("line {d}: control cannot be empty", .{line_no});
                        return error.InvalidConfig;
                    }
                    rule.control = try aa.dupe(u8, val);
                } else if (std.mem.eql(u8, key, "key")) {
                    const parsed = parseKey(val) catch null;
                    if (parsed == null or rule.key_count == max_keys) {
                        if (err_out) |eb| eb.set("line {d}: invalid or too many key '{s}'", .{ line_no, val });
                        return error.InvalidConfig;
                    }
                    rule.key_buf[rule.key_count] = parsed.?;
                    rule.key_count += 1;
                } else {
                    if (err_out) |eb| eb.set("line {d}: unknown key '{s}'", .{ line_no, key });
                    return error.InvalidConfig;
                }
            }

            if (rule.width == 0 and !rule.stretchedX()) {
                if (err_out) |eb| eb.set("line {d}: size width cannot be 0 unless anchor includes both left and right", .{line_no});
                return error.UnstretchedZeroWidth;
            }
            if (rule.height == 0 and !rule.stretchedY()) {
                if (err_out) |eb| eb.set("line {d}: size height cannot be 0 unless anchor includes both top and bottom", .{line_no});
                return error.UnstretchedZeroHeight;
            }

            try list.append(aa, rule);
        }

        return .{
            .rules = try list.toOwnedSlice(aa),
            .arena = arena,
        };
    }
};
