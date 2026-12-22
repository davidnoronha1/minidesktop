//! X11 output discovery.
//!
//! Primary path: a small pure-Zig X11 protocol client talking directly to
//! `$DISPLAY` over the Unix socket using `MIT-MAGIC-COOKIE-1` from
//! `$XAUTHORITY` (or `~/.Xauthority`), then RandR 1.5 `GetMonitors`.
//! Secondary path: dlopen libX11 + libXrandr and call `XRRGetMonitors`.
//! The final `xrandr --listmonitors` parser lives here too so outputs.zig can
//! use it as a CLI fallback.

const std = @import("std");
const linux = std.os.linux;

pub const X11Output = struct {
    name: []const u8,
    x: i32 = 0,
    y: i32 = 0,
    logical_width: u32,
    logical_height: u32,
    scale: f64 = 1.0,
    buffer_width: u32,
    buffer_height: u32,
    make: []const u8 = "",
    model: []const u8 = "",
};

const RawMonitor = struct {
    name_atom: u32,
    x: i16,
    y: i16,
    width: u32,
    height: u32,
    outputs: []u32,
};

const Cookie = struct {
    name: []u8,
    data: []u8,
};

fn be16(data: []const u8, off: usize) ?u16 {
    if (off + 2 > data.len) return null;
    return (@as(u16, data[off]) << 8) | data[off + 1];
}

fn le16(data: []const u8, off: usize) ?u16 {
    if (off + 2 > data.len) return null;
    return @as(u16, data[off]) | (@as(u16, data[off + 1]) << 8);
}

fn le32(data: []const u8, off: usize) ?u32 {
    if (off + 4 > data.len) return null;
    return @as(u32, data[off]) |
        (@as(u32, data[off + 1]) << 8) |
        (@as(u32, data[off + 2]) << 16) |
        (@as(u32, data[off + 3]) << 24);
}

/// Fills `buf` with the local hostname (used to match FamilyLocal
/// Xauthority entries). The returned slice points into `buf`.
fn localHostname(buf: *[std.posix.HOST_NAME_MAX]u8) []const u8 {
    return std.posix.gethostname(buf) catch "";
}

fn matchAuthorityEntry(
    alloc: std.mem.Allocator,
    data: []const u8,
    display_str: []const u8,
    hostname: []const u8,
) !?Cookie {
    var off: usize = 0;
    var fallback: ?Cookie = null;
    while (off < data.len) {
        const family = be16(data, off) orelse break;
        off += 2;
        const addr_len = be16(data, off) orelse break;
        off += 2;
        if (off + addr_len > data.len) break;
        const addr = data[off .. off + addr_len];
        off += addr_len;
        const disp_len = be16(data, off) orelse break;
        off += 2;
        if (off + disp_len > data.len) break;
        const disp = data[off .. off + disp_len];
        off += disp_len;
        const name_len = be16(data, off) orelse break;
        off += 2;
        if (off + name_len > data.len) break;
        const name = data[off .. off + name_len];
        off += name_len;
        const data_len = be16(data, off) orelse break;
        off += 2;
        if (off + data_len > data.len) break;
        const cookie = data[off .. off + data_len];
        off += data_len;

        if (!std.mem.eql(u8, name, "MIT-MAGIC-COOKIE-1")) continue;
        const disp_ok = disp.len == 0 or std.mem.eql(u8, disp, display_str);
        if (!disp_ok) continue;

        const disp_exact = std.mem.eql(u8, disp, display_str);
        const host_exact = hostname.len > 0 and std.mem.eql(u8, addr, hostname);
        const localish = family == 256; // FamilyLocal
        const wild = family == 65535; // FamilyWild
        const good = wild or (localish and host_exact);
        if (good and disp_exact) {
            return .{ .name = try alloc.dupe(u8, name), .data = try alloc.dupe(u8, cookie) };
        }
        if (fallback == null and (wild or localish)) {
            fallback = .{ .name = try alloc.dupe(u8, name), .data = try alloc.dupe(u8, cookie) };
        }
    }
    return fallback;
}

/// Parses an Xauthority file and returns the matching MIT-MAGIC-COOKIE-1
/// entry for the given local display number.
pub fn parseXauthorityCookie(
    alloc: std.mem.Allocator,
    data: []const u8,
    display_num: []const u8,
) !?Cookie {
    var host_buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
    return matchAuthorityEntry(alloc, data, display_num, localHostname(&host_buf));
}

fn readFileAlloc(alloc: std.mem.Allocator, path: []const u8, max: usize) ![]u8 {
    if (path.len == 0 or path.len >= 4096) return error.BadPath;
    var path_z: [4096]u8 = undefined;
    @memcpy(path_z[0..path.len], path);
    path_z[path.len] = 0;
    const rc = linux.openat(
        linux.AT.FDCWD,
        @ptrCast(&path_z),
        .{ .ACCMODE = .RDONLY, .CLOEXEC = true },
        0,
    );
    if (linux.errno(rc) != .SUCCESS) return error.OpenFailed;
    const fd: c_int = @intCast(rc);
    defer _ = std.c.close(fd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var buf: [4096]u8 = undefined;
    while (out.items.len < max) {
        const n = std.c.read(fd, &buf, buf.len);
        if (n < 0) return error.ReadFailed;
        if (n == 0) break;
        const take = @min(@as(usize, @intCast(n)), max - out.items.len);
        try out.appendSlice(alloc, buf[0..take]);
    }
    return try out.toOwnedSlice(alloc);
}

fn loadCookie(alloc: std.mem.Allocator, env: *const std.process.Environ.Map, display_num: []const u8) !?Cookie {
    const xauth_env = env.get("XAUTHORITY") orelse "";
    var path: []const u8 = xauth_env;
    var owned_path: ?[]u8 = null;
    if (path.len == 0) {
        if (env.get("HOME")) |home| {
            owned_path = try std.fs.path.join(alloc, &.{ home, ".Xauthority" });
            path = owned_path.?;
        }
    }
    defer if (owned_path) |p| alloc.free(p);
    if (path.len == 0) return null;
    const raw = readFileAlloc(alloc, path, 1024 * 1024) catch return null;
    defer alloc.free(raw);
    return try parseXauthorityCookie(alloc, raw, display_num);
}

const ParsedDisplay = struct {
    number: []const u8,
};

/// Parses `DISPLAY` into a local display number. Accepts `:0`, `:0.0`,
/// `unix:0`, and `unix:0.0`; remote TCP displays are not supported here.
pub fn parseDisplay(display: []const u8) ?ParsedDisplay {
    if (display.len == 0) return null;
    const colon = std.mem.indexOfScalar(u8, display, ':') orelse return null;
    const host = display[0..colon];
    if (host.len != 0 and !std.mem.eql(u8, host, "unix")) return null;
    const rest = display[colon + 1 ..];
    const dot = std.mem.indexOfScalar(u8, rest, '.') orelse rest.len;
    const num = rest[0..dot];
    if (num.len == 0) return null;
    for (num) |ch| if (ch < '0' or ch > '9') return null;
    return .{ .number = num };
}

fn sendAll(fd: c_int, data: []const u8) !void {
    var off: usize = 0;
    while (off < data.len) {
        const rc = std.c.write(fd, data.ptr + off, data.len - off);
        if (rc <= 0) return error.WriteFailed;
        off += @intCast(rc);
    }
}

fn readExact(fd: c_int, buf: []u8) !void {
    var off: usize = 0;
    while (off < buf.len) {
        var fds = [1]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
        const pr = std.posix.poll(&fds, 2000) catch return error.PollFailed;
        if (pr == 0) return error.Timeout;
        const n = std.c.read(fd, buf.ptr + off, buf.len - off);
        if (n < 0) return error.ReadFailed;
        if (n == 0) return error.ConnectionClosed;
        off += @intCast(n);
    }
}

fn writeSetupRequest(alloc: std.mem.Allocator, cookie: ?Cookie) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    const name = if (cookie) |c| c.name else "";
    const data = if (cookie) |c| c.data else "";
    try out.append(alloc, 'l'); // little endian
    try out.append(alloc, 0);
    try out.appendSlice(alloc, &[_]u8{ 11, 0, 0, 0 }); // protocol 11.0
    try out.appendSlice(alloc, &[_]u8{ @intCast(name.len & 0xff), @intCast(name.len >> 8) });
    try out.appendSlice(alloc, &[_]u8{ @intCast(data.len & 0xff), @intCast(data.len >> 8) });
    try out.appendSlice(alloc, &[_]u8{ 0, 0 });
    try out.appendSlice(alloc, name);
    while (out.items.len % 4 != 0) try out.append(alloc, 0);
    try out.appendSlice(alloc, data);
    while (out.items.len % 4 != 0) try out.append(alloc, 0);
    return try out.toOwnedSlice(alloc);
}

const Setup = struct {
    root: u32,
    screen_width: u32,
    screen_height: u32,
};

fn connectUnixSocket(display_num: []const u8) !c_int {
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.SocketFailed;
    const fd: c_int = @intCast(rc);
    errdefer _ = std.c.close(fd);

    var path_buf: [108]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "/tmp/.X11-unix/X{s}", .{display_num}) catch return error.PathTooLong;
    var addr: linux.sockaddr.un = undefined;
    @memset(&addr.path, 0);
    addr.family = linux.AF.UNIX;
    @memcpy(addr.path[0..path.len], path);
    addr.path[path.len] = 0;
    const len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + path.len + 1);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), len)) == .SUCCESS) return fd;

    // Fallback: Linux abstract namespace socket "@/tmp/.X11-unix/X0".
    var aaddr: linux.sockaddr.un = undefined;
    @memset(&aaddr.path, 0);
    aaddr.family = linux.AF.UNIX;
    aaddr.path[0] = 0;
    const apath = std.fmt.bufPrint(aaddr.path[1..], "/tmp/.X11-unix/X{s}", .{display_num}) catch return error.PathTooLong;
    const alen: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + apath.len);
    if (linux.errno(linux.connect(fd, @ptrCast(&aaddr), alen)) == .SUCCESS) return fd;
    return error.ConnectFailed;
}

fn parseSetupBlock(reply: []const u8) !Setup {
    if (reply.len < 8) return error.BadSetup;
    const status = reply[0];
    if (status == 0) return error.SetupFailed;
    if (status != 1) return error.SetupFailed;
    const extra_units = le16(reply, 6) orelse return error.BadSetup;
    const total = 8 + @as(usize, extra_units) * 4;
    if (reply.len < total) return error.BadSetup;
    const body = reply[8..total];
    if (body.len < 32) return error.BadSetup;
    const vendor_len = le16(body, 16) orelse return error.BadSetup;
    const num_formats = body[21];
    var off: usize = 32;
    off += (@as(usize, vendor_len) + 3) & ~@as(usize, 3);
    off += @as(usize, num_formats) * 8;
    if (off + 40 > body.len) return error.BadSetup;
    const root = le32(body, off) orelse return error.BadSetup;
    const sw = le16(body, off + 20) orelse 0;
    const sh = le16(body, off + 22) orelse 0;
    return .{ .root = root, .screen_width = sw, .screen_height = sh };
}

fn doSetup(alloc: std.mem.Allocator, fd: c_int, cookie: ?Cookie) !Setup {
    const req = try writeSetupRequest(alloc, cookie);
    defer alloc.free(req);
    try sendAll(fd, req);
    var hdr: [8]u8 = undefined;
    try readExact(fd, &hdr);
    const status = hdr[0];
    if (status != 1) return error.SetupFailed;
    const extra_units = le16(&hdr, 6) orelse return error.BadSetup;
    const extra = @as(usize, extra_units) * 4;
    const full = try alloc.alloc(u8, 8 + extra);
    defer alloc.free(full);
    @memcpy(full[0..8], &hdr);
    if (extra > 0) try readExact(fd, full[8..]);
    return try parseSetupBlock(full);
}

const XConn = struct {
    alloc: std.mem.Allocator,
    fd: c_int,
    setup: Setup,

    fn send(self: *XConn, data: []const u8) !void {
        try sendAll(self.fd, data);
    }

    /// Sends a request and reads the reply body. Returns full reply bytes,
    /// including the 32-byte header.
    fn request(self: *XConn, req: []const u8) ![]u8 {
        try sendAll(self.fd, req);
        while (true) {
            var hdr: [32]u8 = undefined;
            try readExact(self.fd, &hdr);
            const rtype = hdr[0];
            if (rtype == 1) {
                const extra_words = le32(&hdr, 4) orelse return error.BadReply;
                const total = 32 + @as(usize, extra_words) * 4;
                if (total > 16 * 1024 * 1024) return error.ReplyTooLarge;
                const buf = try self.alloc.alloc(u8, total);
                @memcpy(buf[0..32], &hdr);
                if (total > 32) try readExact(self.fd, buf[32..]);
                return buf;
            }
            if (rtype == 0) return error.X11Error;
            if (rtype == 35 or rtype == (35 | 0x80)) {
                // GenericEvent carries `length` extra 4-byte words; skip them.
                const extra_words = le32(&hdr, 4) orelse return error.BadReply;
                const extra = @as(usize, extra_words) * 4;
                if (extra > 16 * 1024 * 1024) return error.ReplyTooLarge;
                var skip: [256]u8 = undefined;
                var left = extra;
                while (left > 0) {
                    const n = @min(left, skip.len);
                    try readExact(self.fd, skip[0..n]);
                    left -= n;
                }
                continue;
            }
            // Core events are exactly 32 bytes; ignore them.
            continue;
        }
    }

    fn queryExtension(self: *XConn, name: []const u8) !u8 {
        const padded = (name.len + 3) & ~@as(usize, 3);
        const total = 8 + padded;
        const req = try self.alloc.alloc(u8, total);
        defer self.alloc.free(req);
        @memset(req, 0);
        req[0] = 98; // QueryExtension
        req[2] = @intCast(total / 4);
        req[3] = 0;
        req[4] = @intCast(name.len & 0xff);
        req[5] = @intCast(name.len >> 8);
        @memcpy(req[8 .. 8 + name.len], name);
        const rep = try self.request(req);
        defer self.alloc.free(rep);
        if (rep[8] == 0) return error.ExtensionMissing;
        return rep[9];
    }

    fn randrQueryVersion(self: *XConn, randr_op: u8) !struct { major: u32, minor: u32 } {
        var req: [12]u8 = .{ 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
        req[0] = randr_op;
        req[1] = 0;
        req[2] = 3;
        req[4] = 1; // client major 1
        req[8] = 5; // client minor 5
        const rep = try self.request(&req);
        defer self.alloc.free(rep);
        return .{
            .major = le32(rep, 8) orelse return error.BadReply,
            .minor = le32(rep, 12) orelse return error.BadReply,
        };
    }

    fn getMonitors(self: *XConn, randr_op: u8) ![]u8 {
        var req: [12]u8 = .{ 0, 0, 3, 0, 0, 0, 0, 0, 1, 0, 0, 0 };
        req[0] = randr_op;
        req[1] = 42;
        req[2] = 3;
        req[3] = 0;
        const root = self.setup.root;
        req[4] = @intCast(root & 0xff);
        req[5] = @intCast((root >> 8) & 0xff);
        req[6] = @intCast((root >> 16) & 0xff);
        req[7] = @intCast((root >> 24) & 0xff);
        req[8] = 1; // get_active
        return try self.request(&req);
    }

    fn getAtomName(self: *XConn, atom: u32) ![]u8 {
        var req: [8]u8 = .{ 17, 0, 2, 0, 0, 0, 0, 0 };
        req[4] = @intCast(atom & 0xff);
        req[5] = @intCast((atom >> 8) & 0xff);
        req[6] = @intCast((atom >> 16) & 0xff);
        req[7] = @intCast((atom >> 24) & 0xff);
        const rep = try self.request(&req);
        defer self.alloc.free(rep);
        const name_len = le16(rep, 8) orelse return error.BadReply;
        if (rep.len < 32 + name_len) return error.BadReply;
        return try self.alloc.dupe(u8, rep[32 .. 32 + name_len]);
    }

    fn getOutputName(self: *XConn, randr_op: u8, output: u32) ![]u8 {
        var req: [12]u8 = .{ 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
        req[0] = randr_op;
        req[1] = 9;
        req[2] = 3;
        req[4] = @intCast(output & 0xff);
        req[5] = @intCast((output >> 8) & 0xff);
        req[6] = @intCast((output >> 16) & 0xff);
        req[7] = @intCast((output >> 24) & 0xff);
        const rep = try self.request(&req);
        defer self.alloc.free(rep);
        if (rep.len < 36) return error.BadReply;
        if (rep[1] != 0) return error.OutputInfoFailed;
        const num_crtcs = le16(rep, 26) orelse return error.BadReply;
        const num_modes = le16(rep, 28) orelse return error.BadReply;
        const num_clones = le16(rep, 32) orelse return error.BadReply;
        const name_len = le16(rep, 34) orelse return error.BadReply;
        const name_off = 36 + (@as(usize, num_crtcs) + num_modes + num_clones) * 4;
        if (rep.len < name_off + name_len) return error.BadReply;
        return try self.alloc.dupe(u8, rep[name_off .. name_off + name_len]);
    }
};

fn parseMonitorsReply(alloc: std.mem.Allocator, reply: []const u8) ![]RawMonitor {
    if (reply.len < 32) return error.BadReply;
    const nmon = le32(reply, 12) orelse return error.BadReply;
    var list: std.ArrayList(RawMonitor) = .empty;
    errdefer list.deinit(alloc);
    var off: usize = 32;
    var i: u32 = 0;
    while (i < nmon) : (i += 1) {
        if (off + 24 > reply.len) return error.BadReply;
        const name_atom = le32(reply, off) orelse return error.BadReply;
        const nout = le16(reply, off + 6) orelse return error.BadReply;
        const x = @as(i16, @bitCast(le16(reply, off + 8) orelse 0));
        const y = @as(i16, @bitCast(le16(reply, off + 10) orelse 0));
        const w = le16(reply, off + 12) orelse return error.BadReply;
        const h = le16(reply, off + 14) orelse return error.BadReply;
        const out_bytes = @as(usize, nout) * 4;
        if (off + 24 + out_bytes > reply.len) return error.BadReply;
        const outputs = try alloc.alloc(u32, nout);
        var j: usize = 0;
        while (j < nout) : (j += 1) {
            outputs[j] = le32(reply, off + 24 + j * 4) orelse 0;
        }
        try list.append(alloc, .{
            .name_atom = name_atom,
            .x = x,
            .y = y,
            .width = w,
            .height = h,
            .outputs = outputs,
        });
        off += 24 + out_bytes;
    }
    return try list.toOwnedSlice(alloc);
}

fn validateAndReadSetup(alloc: std.mem.Allocator, fd: c_int, cookie: ?Cookie) !Setup {
    return try doSetup(alloc, fd, cookie);
}

/// Pure-Zig X11 + RandR GetMonitors discovery.
/// All intermediate wire buffers live in an internal arena; only the
/// returned slice and its strings are allocated from `out_alloc`.
pub fn queryPureZig(out_alloc: std.mem.Allocator, env: *const std.process.Environ.Map) ![]X11Output {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    const outs = try queryPureZigInner(alloc, env);
    return try dupeOutputs(out_alloc, outs);
}

fn dupeOutputs(alloc: std.mem.Allocator, src: []const X11Output) ![]X11Output {
    const out = try alloc.alloc(X11Output, src.len);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |o| alloc.free(o.name);
        alloc.free(out);
    }
    for (src, 0..) |o, i| {
        out[i] = o;
        out[i].name = try alloc.dupe(u8, o.name);
        out[i].make = "";
        out[i].model = "";
        done += 1;
    }
    return out;
}

fn queryPureZigInner(alloc: std.mem.Allocator, env: *const std.process.Environ.Map) ![]X11Output {
    const display = env.get("DISPLAY") orelse return error.NoDisplay;
    const parsed = parseDisplay(display) orelse return error.UnsupportedDisplay;
    const cookie = try loadCookie(alloc, env, parsed.number);
    defer if (cookie) |c| {
        alloc.free(c.name);
        alloc.free(c.data);
    };

    var fd = try connectUnixSocket(parsed.number);
    // Closes whichever connection is current when we return (including the
    // error paths of the unauthenticated retry below).
    defer _ = std.c.close(fd);
    var setup: Setup = undefined;
    if (validateAndReadSetup(alloc, fd, cookie)) |s| {
        setup = s;
    } else |_| {
        // Retry on a fresh connection without auth for servers configured with
        // `-ac` / local open auth (e.g. some Xwayland setups).
        _ = std.c.close(fd);
        fd = -1;
        fd = try connectUnixSocket(parsed.number);
        setup = try validateAndReadSetup(alloc, fd, null);
    }

    var conn = XConn{ .alloc = alloc, .fd = fd, .setup = setup };
    const randr_op = conn.queryExtension("RANDR") catch {
        if (setup.screen_width > 0 and setup.screen_height > 0) {
            const outs = try alloc.alloc(X11Output, 1);
            outs[0] = .{
                .name = try alloc.dupe(u8, "screen"),
                .logical_width = setup.screen_width,
                .logical_height = setup.screen_height,
                .buffer_width = setup.screen_width,
                .buffer_height = setup.screen_height,
            };
            return outs;
        }
        return error.NoOutputs;
    };
    const ver = conn.randrQueryVersion(randr_op) catch return error.RandrFailed;
    if (!(ver.major > 1 or (ver.major == 1 and ver.minor >= 5))) {
        // Older RandR: fall back to screen dimensions rather than failing.
        if (setup.screen_width > 0 and setup.screen_height > 0) {
            const outs = try alloc.alloc(X11Output, 1);
            outs[0] = .{
                .name = try alloc.dupe(u8, "screen"),
                .logical_width = setup.screen_width,
                .logical_height = setup.screen_height,
                .buffer_width = setup.screen_width,
                .buffer_height = setup.screen_height,
            };
            return outs;
        }
        return error.RandrTooOld;
    }

    const reply = try conn.getMonitors(randr_op);
    const raw = try parseMonitorsReply(alloc, reply);
    if (raw.len == 0) return error.NoOutputs;

    var out: std.ArrayList(X11Output) = .empty;
    errdefer out.deinit(alloc);
    for (raw) |m| {
        if (m.width == 0 or m.height == 0) continue;
        var name: []const u8 = "";
        if (m.name_atom != 0) {
            name = conn.getAtomName(m.name_atom) catch "";
        }
        if (name.len == 0 and m.outputs.len > 0) {
            name = conn.getOutputName(randr_op, m.outputs[0]) catch "";
        }
        if (name.len == 0) {
            name = try std.fmt.allocPrint(alloc, "monitor-{d}", .{out.items.len});
        }
        try out.append(alloc, .{
            .name = name,
            .x = m.x,
            .y = m.y,
            .logical_width = m.width,
            .logical_height = m.height,
            .buffer_width = m.width,
            .buffer_height = m.height,
        });
    }
    if (out.items.len == 0) return error.NoOutputs;
    std.mem.sort(X11Output, out.items, {}, struct {
        fn lessThan(_: void, a: X11Output, b: X11Output) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);
    return try out.toOwnedSlice(alloc);
}

// --- dlopen libX11/libXrandr fallback --------------------------------------

const XRRMonitorInfo = extern struct {
    name: ?[*:0]u8,
    primary: c_int,
    automatic: c_int,
    noutput: c_int,
    x: c_int,
    y: c_int,
    width: c_int,
    height: c_int,
    mwidth: c_int,
    mheight: c_int,
    outputs: ?[*]c_ulong,
};

const XOpenDisplayFn = *const fn (?[*:0]const u8) callconv(.c) ?*anyopaque;
const XDefaultScreenFn = *const fn (*anyopaque) callconv(.c) c_int;
const XRootWindowFn = *const fn (*anyopaque, c_int) callconv(.c) c_ulong;
const XCloseDisplayFn = *const fn (*anyopaque) callconv(.c) c_int;
const XRRGetMonitorsFn = *const fn (*anyopaque, c_ulong, c_int, *c_int) callconv(.c) ?[*]XRRMonitorInfo;
const XRRFreeMonitorsFn = *const fn (?[*]XRRMonitorInfo) callconv(.c) void;
const XErrorHandlerFn = *const fn (?*anyopaque, ?*anyopaque) callconv(.c) c_int;
const XSetErrorHandlerFn = *const fn (?XErrorHandlerFn) callconv(.c) ?XErrorHandlerFn;
const XRRQueryExtensionFn = *const fn (*anyopaque, *c_int, *c_int) callconv(.c) c_int;
const XRRQueryVersionFn = *const fn (*anyopaque, *c_int, *c_int) callconv(.c) c_int;

/// Xlib's default error handler prints and calls exit(); never let a
/// failed RandR request take the launcher down.
fn ignoreXError(_: ?*anyopaque, _: ?*anyopaque) callconv(.c) c_int {
    return 0;
}

fn loadSym(handle: *anyopaque, comptime T: type, name: [*:0]const u8) !T {
    const p = std.c.dlsym(handle, name) orelse return error.SymbolMissing;
    return @ptrCast(@alignCast(p));
}

/// dlopen'd libX11 + libXrandr fallback (`XRRGetMonitors`).
pub fn queryViaLibXrandr(alloc: std.mem.Allocator) ![]X11Output {
    const x11 = std.c.dlopen("libX11.so.6", .{ .NOW = true }) orelse
        std.c.dlopen("libX11.so", .{ .NOW = true }) orelse return error.LibX11Missing;
    defer _ = std.c.dlclose(x11);
    const xrandr = std.c.dlopen("libXrandr.so.2", .{ .NOW = true }) orelse
        std.c.dlopen("libXrandr.so", .{ .NOW = true }) orelse return error.LibXrandrMissing;
    defer _ = std.c.dlclose(xrandr);

    const x_open_display = try loadSym(x11, XOpenDisplayFn, "XOpenDisplay");
    const x_default_screen = try loadSym(x11, XDefaultScreenFn, "XDefaultScreen");
    const x_root_window = try loadSym(x11, XRootWindowFn, "XRootWindow");
    const x_close_display = try loadSym(x11, XCloseDisplayFn, "XCloseDisplay");
    const xrr_get_monitors = try loadSym(xrandr, XRRGetMonitorsFn, "XRRGetMonitors");
    const xrr_free_monitors = try loadSym(xrandr, XRRFreeMonitorsFn, "XRRFreeMonitors");
    const x_set_error_handler = try loadSym(x11, XSetErrorHandlerFn, "XSetErrorHandler");
    const xrr_query_extension = try loadSym(xrandr, XRRQueryExtensionFn, "XRRQueryExtension");
    const xrr_query_version = try loadSym(xrandr, XRRQueryVersionFn, "XRRQueryVersion");

    const prev_handler = x_set_error_handler(ignoreXError);
    defer _ = x_set_error_handler(prev_handler);

    const dpy = x_open_display(null) orelse return error.XOpenDisplayFailed;
    defer _ = x_close_display(dpy);

    var ev_base: c_int = 0;
    var err_base: c_int = 0;
    if (xrr_query_extension(dpy, &ev_base, &err_base) == 0) return error.RandrMissing;
    var vmaj: c_int = 0;
    var vmin: c_int = 0;
    if (xrr_query_version(dpy, &vmaj, &vmin) == 0) return error.RandrMissing;
    if (vmaj < 1 or (vmaj == 1 and vmin < 5)) return error.RandrTooOld;

    const screen = x_default_screen(dpy);
    const root = x_root_window(dpy, screen);
    var nmon: c_int = 0;
    const mons = xrr_get_monitors(dpy, root, 1, &nmon) orelse return error.GetMonitorsFailed;
    defer xrr_free_monitors(mons);

    var list: std.ArrayList(X11Output) = .empty;
    errdefer list.deinit(alloc);
    const count: usize = if (nmon > 0) @intCast(nmon) else 0;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const m = mons[i];
        if (m.width <= 0 or m.height <= 0) continue;
        const name = if (m.name) |np| std.mem.span(np) else "";
        const name_copy = if (name.len > 0)
            try alloc.dupe(u8, name)
        else
            try std.fmt.allocPrint(alloc, "monitor-{d}", .{i});
        try list.append(alloc, .{
            .name = name_copy,
            .x = m.x,
            .y = m.y,
            .logical_width = @intCast(m.width),
            .logical_height = @intCast(m.height),
            .buffer_width = @intCast(m.width),
            .buffer_height = @intCast(m.height),
        });
    }
    if (list.items.len == 0) return error.NoOutputs;
    std.mem.sort(X11Output, list.items, {}, struct {
        fn lessThan(_: void, a: X11Output, b: X11Output) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);
    return try list.toOwnedSlice(alloc);
}

// --- xrandr --listmonitors parser ------------------------------------------

/// Parses `xrandr --listmonitors` output:
///   Monitors: 2
///    0: +*eDP-1 1920/344x1080/194+0+0  eDP-1
///    1: +HDMI-1 2560/600x1440/340+1920+0  HDMI-1
pub fn parseXrandrMonitors(alloc: std.mem.Allocator, text: []const u8) ![]X11Output {
    var list: std.ArrayList(X11Output) = .empty;
    errdefer list.deinit(alloc);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line_raw| {
        const line = std.mem.trim(u8, line_raw, " \t\r");
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "Monitors:")) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        var rest = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (rest.len == 0) continue;
        // Skip + and * markers.
        while (rest.len > 0 and (rest[0] == '+' or rest[0] == '*')) rest = rest[1..];
        var tok = std.mem.tokenizeAny(u8, rest, " \t");
        const name = tok.next() orelse continue;
        const geom = tok.next() orelse continue;
        // Geometry: WIDTH/mmXHEIGHT/mm+X+Y
        const slash1 = std.mem.indexOfScalar(u8, geom, '/') orelse continue;
        const w_str = geom[0..slash1];
        const x_pos = std.mem.indexOfScalar(u8, geom, 'x') orelse continue;
        if (x_pos <= slash1) continue;
        const after_x = geom[x_pos + 1 ..];
        const slash2 = std.mem.indexOfScalar(u8, after_x, '/') orelse continue;
        const h_str = after_x[0..slash2];
        const w = std.fmt.parseInt(u32, w_str, 10) catch continue;
        const h = std.fmt.parseInt(u32, h_str, 10) catch continue;
        if (w == 0 or h == 0) continue;
        // Position: "+X+Y" (either sign) after the height's "/mm".
        var px: i32 = 0;
        var py: i32 = 0;
        const tail = after_x[slash2 + 1 ..];
        if (std.mem.indexOfAny(u8, tail, "+-")) |sx| {
            const pos = tail[sx..];
            if (std.mem.indexOfAnyPos(u8, pos, 1, "+-")) |sy| {
                px = std.fmt.parseInt(i32, pos[0..sy], 10) catch 0;
                py = std.fmt.parseInt(i32, pos[sy..], 10) catch 0;
            }
        }
        try list.append(alloc, .{
            .name = try alloc.dupe(u8, name),
            .x = px,
            .y = py,
            .logical_width = w,
            .logical_height = h,
            .buffer_width = w,
            .buffer_height = h,
        });
    }
    std.mem.sort(X11Output, list.items, {}, struct {
        fn lessThan(_: void, a: X11Output, b: X11Output) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lessThan);
    return try list.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------------------
// Unit tests with fixtures
// ---------------------------------------------------------------------------

test "parse DISPLAY local forms" {
    try std.testing.expectEqualStrings("0", parseDisplay(":0").?.number);
    try std.testing.expectEqualStrings("1", parseDisplay(":1.0").?.number);
    try std.testing.expectEqualStrings("0", parseDisplay("unix:0").?.number);
    try std.testing.expect(parseDisplay("remote:0") == null);
    try std.testing.expect(parseDisplay("") == null);
}

test "parse Xauthority fixture and select MIT-MAGIC-COOKIE-1" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var buf: std.ArrayList(u8) = .empty;
    // Entry 1: FamilyLocal(256), addr "somehost", display "0", MIT-MAGIC-COOKIE-1, cookie AABB...
    try buf.appendSlice(alloc, &[_]u8{ 1, 0, 0, 8 }); // family 256, addr len 8
    try buf.appendSlice(alloc, "somehost");
    try buf.appendSlice(alloc, &[_]u8{ 0, 1, '0' }); // disp len 1, "0"
    const name = "MIT-MAGIC-COOKIE-1";
    try buf.appendSlice(alloc, &[_]u8{ 0, @intCast(name.len) });
    try buf.appendSlice(alloc, name);
    try buf.appendSlice(alloc, &[_]u8{ 0, 4, 0xaa, 0xbb, 0xcc, 0xdd });
    // Entry 2: FamilyWild(65535), empty addr, display "0", cookie 11223344
    try buf.appendSlice(alloc, &[_]u8{ 0xff, 0xff, 0, 0 });
    try buf.appendSlice(alloc, &[_]u8{ 0, 1, '0' });
    try buf.appendSlice(alloc, &[_]u8{ 0, @intCast(name.len) });
    try buf.appendSlice(alloc, name);
    try buf.appendSlice(alloc, &[_]u8{ 0, 4, 0x11, 0x22, 0x33, 0x44 });

    const cookie = (try parseXauthorityCookie(alloc, buf.items, "0")).?;
    try std.testing.expectEqualStrings("MIT-MAGIC-COOKIE-1", cookie.name);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x11, 0x22, 0x33, 0x44 }, cookie.data);
    try std.testing.expect((try parseXauthorityCookie(alloc, buf.items, "7")) == null);
}

test "parse recorded GetMonitors reply fixture" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    // Header (32 bytes): reply=1, pad, seq, length=6, timestamp, nmon=2, noutputs=2, pad12
    // Monitor 1: name atom=100, primary=1, automatic=1, noutput=1, x=0,y=0,w=1920,h=1080, mw=344,mh=194, output=55
    // Monitor 2: name atom=101, noutput=1, x=1920,y=0,w=2560,h=1440, output=56
    // Total monitors body = (24+4)*2 = 56 bytes -> total 88 bytes; reply length=(88-32)/4=14.
    var buf: [88]u8 = undefined;
    @memset(&buf, 0);
    buf[0] = 1;
    buf[4] = 14; // length LE
    buf[12] = 2; // nmonitors
    buf[16] = 2; // noutputs
    // monitor 1 at 32
    buf[32] = 100;
    buf[33 + 4] = 1; // primary
    buf[33 + 5] = 1; // automatic
    buf[32 + 6] = 1; // noutput
    buf[32 + 12] = 0x80; // width 1920 = 0x0780
    buf[32 + 13] = 0x07;
    buf[32 + 14] = 0x38; // height 1080 = 0x0438
    buf[32 + 15] = 0x04;
    buf[32 + 24] = 55; // output id
    // monitor 2 at 32+28=60
    buf[60] = 101;
    buf[60 + 6] = 1;
    buf[60 + 12] = 0x00; // width 2560 = 0x0A00
    buf[60 + 13] = 0x0a;
    buf[60 + 14] = 0xa0; // height 1440 = 0x05A0
    buf[60 + 15] = 0x05;
    buf[60 + 24] = 56;

    const mons = try parseMonitorsReply(alloc, &buf);
    try std.testing.expectEqual(@as(usize, 2), mons.len);
    try std.testing.expectEqual(@as(u32, 100), mons[0].name_atom);
    try std.testing.expectEqual(@as(u32, 1920), mons[0].width);
    try std.testing.expectEqual(@as(u32, 1080), mons[0].height);
    try std.testing.expectEqual(@as(usize, 1), mons[0].outputs.len);
    try std.testing.expectEqual(@as(u32, 55), mons[0].outputs[0]);
    try std.testing.expectEqual(@as(u32, 2560), mons[1].width);
}

test "parse xrandr --listmonitors fixture" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    const sample =
        \\Monitors: 2
        \\ 0: +*eDP-1 1920/344x1080/194+0+0  eDP-1
        \\ 1: +HDMI-1 2560/600x1440/340+1920+0  HDMI-1
        \\
    ;
    const outs = try parseXrandrMonitors(alloc, sample);
    try std.testing.expectEqual(@as(usize, 2), outs.len);
    // Sorted: HDMI-1 then eDP-1
    try std.testing.expectEqualStrings("HDMI-1", outs[0].name);
    try std.testing.expectEqual(@as(i32, 1920), outs[0].x);
    try std.testing.expectEqual(@as(i32, 0), outs[0].y);
    try std.testing.expectEqual(@as(u32, 2560), outs[0].logical_width);
    try std.testing.expectEqual(@as(u32, 1440), outs[0].logical_height);
    try std.testing.expectEqualStrings("eDP-1", outs[1].name);
    try std.testing.expectEqual(@as(u32, 1920), outs[1].logical_width);
    try std.testing.expectEqual(@as(u32, 1080), outs[1].logical_height);
}

test "force analysis of the live query paths" {
    _ = &queryPureZig;
    _ = &queryViaLibXrandr;
}

test "connection setup reply fixture yields root window and screen size" {
    // Success reply: status 1, protocol 11.0, then a body with a 4-byte
    // vendor ("Test"), one pixmap format and one SCREEN.
    var body: [32 + 4 + 8 + 40]u8 = undefined;
    @memset(&body, 0);
    body[16] = 4; // vendor length
    body[20] = 1; // number of screens
    body[21] = 1; // number of pixmap formats
    @memcpy(body[32..36], "Test");
    const scr = 32 + 4 + 8;
    std.mem.writeInt(u32, body[scr..][0..4], 0x0000_04a7, .little); // root
    std.mem.writeInt(u16, body[scr + 20 ..][0..2], 3840, .little);
    std.mem.writeInt(u16, body[scr + 22 ..][0..2], 1080, .little);
    var reply: [8 + body.len]u8 = undefined;
    reply[0] = 1;
    reply[1] = 0;
    std.mem.writeInt(u16, reply[2..4], 11, .little);
    std.mem.writeInt(u16, reply[4..6], 0, .little);
    std.mem.writeInt(u16, reply[6..8], body.len / 4, .little);
    @memcpy(reply[8..], &body);
    const setup = try parseSetupBlock(&reply);
    try std.testing.expectEqual(@as(u32, 0x4a7), setup.root);
    try std.testing.expectEqual(@as(u32, 3840), setup.screen_width);
    try std.testing.expectEqual(@as(u32, 1080), setup.screen_height);

    // Failed setup (status 0) and truncated bodies are rejected.
    var failed = reply;
    failed[0] = 0;
    try std.testing.expectError(error.SetupFailed, parseSetupBlock(&failed));
    try std.testing.expectError(error.BadSetup, parseSetupBlock(reply[0 .. reply.len - 4]));
    var lying = reply;
    std.mem.writeInt(u16, lying[8 + 16 ..][0..2], 4000, .little); // vendor overruns
    try std.testing.expectError(error.BadSetup, parseSetupBlock(&lying));
}

test "GetMonitors parser bounds-checks counts against reply length" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var buf: [32 + 24 + 4]u8 = undefined;
    @memset(&buf, 0);
    buf[0] = 1;
    buf[12] = 1; // one monitor
    std.mem.writeInt(u16, buf[32 + 6 ..][0..2], 1, .little); // one output
    std.mem.writeInt(i16, buf[32 + 8 ..][0..2], -1280, .little); // x
    std.mem.writeInt(i16, buf[32 + 10 ..][0..2], 200, .little); // y
    std.mem.writeInt(u16, buf[32 + 12 ..][0..2], 1280, .little);
    std.mem.writeInt(u16, buf[32 + 14 ..][0..2], 1024, .little);
    const mons = try parseMonitorsReply(alloc, &buf);
    try std.testing.expectEqual(@as(i16, -1280), mons[0].x);
    try std.testing.expectEqual(@as(i16, 200), mons[0].y);

    // Claims 2 monitors but only carries one.
    var two = buf;
    two[12] = 2;
    try std.testing.expectError(error.BadReply, parseMonitorsReply(alloc, &two));
    // Claims 300 outputs on the monitor.
    var many = buf;
    std.mem.writeInt(u16, many[32 + 6 ..][0..2], 300, .little);
    try std.testing.expectError(error.BadReply, parseMonitorsReply(alloc, &many));
    try std.testing.expectError(error.BadReply, parseMonitorsReply(alloc, buf[0..20]));
}

test "Xauthority prefers an exact FamilyLocal hostname match over a later wildcard" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();
    const name = "MIT-MAGIC-COOKIE-1";
    var buf: std.ArrayList(u8) = .empty;
    // Truncated garbage after valid entries must not be read past.
    try buf.appendSlice(alloc, &[_]u8{ 1, 0, 0, 6 });
    try buf.appendSlice(alloc, "myhost");
    try buf.appendSlice(alloc, &[_]u8{ 0, 1, '1' });
    try buf.appendSlice(alloc, &[_]u8{ 0, @intCast(name.len) });
    try buf.appendSlice(alloc, name);
    try buf.appendSlice(alloc, &[_]u8{ 0, 2, 0xde, 0xad });
    try buf.appendSlice(alloc, &[_]u8{ 0xff, 0xff, 0, 0, 0, 1, '1', 0, 18 });
    const c = (try matchAuthorityEntry(alloc, buf.items, "1", "myhost")).?;
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0xde, 0xad }, c.data);
    // Different host: FamilyLocal entry still usable as fallback (single-host
    // Xauthority files are common), wildcard is truncated so ignored.
    const f = (try matchAuthorityEntry(alloc, buf.items, "1", "otherhost")).?;
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0xde, 0xad }, f.data);
}
