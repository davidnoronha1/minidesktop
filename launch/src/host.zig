//! What the page can ask of the system. `functions` lists it all; the modes that use a function name
//! it in their `needs` (see ui/mode.ts), and ui/host.ts has the types.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");
const Apps = @import("apps.zig").Apps;

/// Called as `POST /_md/call/<name>`, with the argument and the result as JSON.
/// Each is `fn (*Host, Allocator, Args) !Result`; the allocator lasts as long as the request.
const functions = .{
    .{ "apps.list", appsList },
    .{ "apps.icons", appsIcons },
    .{ "apps.launch", appsLaunch },
    .{ "open.url", openUrl },
};

const NoArgs = struct {};

const AppInfo = struct { id: []const u8, name: []const u8, generic: []const u8, keywords: []const u8, uses: u32 };

fn appsList(self: *Host, arena: Allocator, _: NoArgs) ![]const AppInfo {
    try self.apps.load();
    var list: std.ArrayList(AppInfo) = .empty;
    for (self.apps.entries.?.keys()) |id| {
        const app = self.apps.get(id) orelse continue;
        try list.append(arena, .{
            .id = id,
            .name = app.name,
            .generic = app.generic,
            .keywords = app.keywords,
            .uses = self.apps.usage.map.get(id) orelse 0,
        });
    }
    return list.items;
}

/// `data:` URLs by application; one without an icon is left out.
fn appsIcons(self: *Host, arena: Allocator, args: struct { ids: []const []const u8 }) !std.json.ArrayHashMap([]const u8) {
    var icons: std.json.ArrayHashMap([]const u8) = .{};
    for (args.ids) |id| {
        const app = self.apps.get(id) orelse continue;
        const url = self.apps.icons.find(arena, app.icon, "") orelse continue;
        try icons.map.put(arena, id, url);
    }
    return icons;
}

fn appsLaunch(self: *Host, arena: Allocator, args: struct { id: []const u8 }) !void {
    try self.apps.launch(arena, args.id);
}

fn openUrl(_: *Host, arena: Allocator, args: struct { url: []const u8 }) !void {
    if (!isWebUrl(args.url)) return error.NotAWebAddress;
    try aerogel.utils.spawnDetached(arena, &.{ "xdg-open", args.url });
}

/// Only what a browser opens: xdg-open would also run handlers for files and other schemes.
pub fn isWebUrl(url: []const u8) bool {
    for (url) |ch| if (ch <= ' ' or ch == 0x7f) return false;
    const uri = std.Uri.parse(url) catch return false;
    return (std.mem.eql(u8, uri.scheme, "https") or std.mem.eql(u8, uri.scheme, "http")) and uri.host != null;
}

const js_mime = "text/javascript; charset=utf-8";
const Asset = struct { path: []const u8, mime: []const u8, body: []const u8 };

/// Built by Vite into dist/. The page itself holds no secret: the token is in its address.
const assets = [_]Asset{
    .{ .path = "/app.js", .mime = js_mime, .body = @embedFile("launch_js") },
    .{ .path = "/chunk-math.js", .mime = js_mime, .body = @embedFile("launch_math_js") },
    .{ .path = "/app.css", .mime = "text/css; charset=utf-8", .body = @embedFile("launch_css") },
};

pub const Host = struct {
    apps: *Apps,
    server: *aerogel.BridgeHttpServer,
    /// Every call needs it.
    token: [32]u8,

    const call_path = "/_md/call/";

    pub fn middleware(ctx: ?*anyopaque, req: *aerogel.Request, res: *aerogel.Response, _: *const aerogel.Next) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(ctx.?));
        if (std.mem.eql(u8, req.method, "GET")) {
            if (std.mem.eql(u8, req.path, "/"))
                return self.server.sendWithSecurityHeaders(res, "text/html; charset=utf-8", @embedFile("launch_html"), null);
            for (assets) |asset| {
                if (std.mem.eql(u8, req.path, asset.path)) return self.server.sendWithSecurityHeaders(res, asset.mime, asset.body, null);
            }
        }
        // Never call `next`: aerogel's file server would expose the current directory.
        if (!std.mem.startsWith(u8, req.path, call_path) or !std.mem.eql(u8, req.method, "POST")) return res.notFound("not found");
        if (!self.tokenMatches(req.header("X-MD-Token") orelse "")) return res.send(403, "text/plain; charset=utf-8", "invalid token");
        const reply = self.call(req.arena, req.path[call_path.len..], req.body) catch |err| {
            return res.send(400, "text/plain; charset=utf-8", @errorName(err));
        };
        try res.send(200, "application/json", reply);
    }

    /// Runs the function `name`; JSON in and out.
    pub fn call(self: *Host, arena: Allocator, name: []const u8, body: []const u8) ![]const u8 {
        inline for (functions) |entry| {
            if (std.mem.eql(u8, name, entry[0])) {
                const Args = @typeInfo(@TypeOf(entry[1])).@"fn".param_types[2].?;
                const args = try std.json.parseFromSliceLeaky(Args, arena, body, .{});
                const result = try entry[1](self, arena, args);
                return if (@TypeOf(result) == void) "null" else std.json.Stringify.valueAlloc(arena, result, .{});
            }
        }
        return error.UnknownFunction;
    }

    fn tokenMatches(self: *const Host, candidate: []const u8) bool {
        if (candidate.len != self.token.len) return false;
        return std.crypto.timing_safe.eql([32]u8, self.token, candidate[0..32].*);
    }
};
