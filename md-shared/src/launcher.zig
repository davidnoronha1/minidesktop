//! Everything a launcher can search and act on, set up together. A new launcher needs this, a
//! window and a page; launch/src/main.zig is one. To offer less, register the capabilities one
//! by one instead, as other apps do.

const std = @import("std");
const aerogel = @import("aerogel");
const apps = @import("apps.zig");
const chat = @import("chat.zig");
const provider = @import("provider.zig");

pub const Sources = struct {
    /// What `apps`, `windows` and `open` know about installed applications.
    installed: apps.Apps,
    apps: apps.AppsCap,
    windows: @import("windows.zig").WindowsCap,
    tabs: @import("tabs.zig").TabsCap = .{},
    files: @import("files.zig").Files = .{ .roots = &roots },
    clipboard: @import("clipboard.zig").ClipboardCap = .{},
    open: @import("open.zig").OpenCap,
    ai: chat.Capability = .{
        .load = provider.load,
        .instructions = provider.inline_system_prompt,
        .mode = .replace,
    },
    chat: @import("chat_window.zig").ChatWindowCap = .{},

    /// The fields that are capabilities, which pages call by the same names.
    const names = .{ "files", "apps", "windows", "tabs", "open", "ai", "chat", "clipboard" };

    /// For `builtinFs`, which file search and previews need.
    pub const roots = [_]aerogel.builtin_fs.Root{.{ .path = "~", .access = .read }};

    /// For `permissions`: every function of these capabilities, and those of `builtinFs` that read.
    pub const functions: []const []const u8 = blk: {
        var all: []const []const u8 = &.{ "fs_search", "fs_list", "fs_preview", "fs_open", "fs_revoke" };
        for (names) |name| {
            for (std.meta.fieldNames(@FieldType(Sources, name).Command)) |command| {
                all = all ++ [_][]const u8{name ++ "." ++ command};
            }
        }
        break :blk all;
    };

    /// `self` must stay where it is, and `arena` last, until the app has ended. `app_id` is the
    /// launcher's own: its windows are left out, and how often applications are used is kept under it.
    pub fn init(self: *Sources, arena: std.mem.Allocator, io: std.Io, environ_map: *const std.process.Environ.Map, app_id: []const u8) !void {
        self.* = .{
            .installed = try .init(arena, io, environ_map, app_id),
            .apps = .{ .apps = &self.installed },
            .windows = .{ .apps = &self.installed, .own = app_id },
            .open = .{ .apps = &self.installed },
        };
        self.installed.include = apps.includeApplication;
    }

    pub fn capabilities(self: *Sources) [names.len]aerogel.Capability {
        var all: [names.len]aerogel.Capability = undefined;
        inline for (names, &all) |name, *capability| capability.* = .init(name, &@field(self, name));
        return all;
    }
};

const testing = std.testing;

test "launcher: pages may call every source by name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const environ: std.process.Environ.Map = .init(arena.allocator());
    var sources: Sources = undefined;
    try sources.init(arena.allocator(), testing.io, &environ, "test");
    for (sources.capabilities()) |capability| {
        for (capability.vtable.commands) |command| {
            const name = try std.mem.concat(arena.allocator(), u8, &.{ capability.name, ".", command });
            for (Sources.functions) |function| {
                if (std.mem.eql(u8, function, name)) break;
            } else return error.FunctionNotAllowed;
        }
    }
    try testing.expectEqualStrings("test", sources.windows.own);
}
