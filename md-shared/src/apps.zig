//! The installed applications: what their `.desktop` files say, how to start them, and how often
//! each was started from here.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ.Map;
const aerogel = @import("aerogel");
const icons_mod = aerogel.utils.icons;

const ini = icons_mod.parseIniValue;
const section = "Desktop Entry";

pub const Entry = struct {
    /// The desktop file ID, `foot.desktop`, or for one of its actions `foot.desktop:new`.
    id: []const u8,
    /// The application's name if this is an action, else empty.
    action_of: []const u8 = "",
    name: []const u8,
    generic: []const u8,
    keywords: []const u8,
    icon: []const u8,
    exec: []const u8,
    /// `StartupWMClass`: the app ID of its windows, if that isn't the file's name.
    wm_class: []const u8 = "",
    /// Working directory; empty for the default.
    path: []const u8,
    terminal: bool,
};

const Usage = std.json.ArrayHashMap(u32);

pub const Apps = struct {
    /// Everything here lives until the process ends.
    arena: Allocator,
    io: std.Io,
    env: *const Environ,
    icons: icons_mod.Icons,
    /// Null until `load`.
    entries: ?std.array_hash_map.String(Entry) = null,
    usage: Usage = .{},
    include: ?*const fn (Entry) bool = null,
    usage_path: []const u8,

    pub fn init(arena: Allocator, io: std.Io, env: *const Environ, usage_id: ?[]const u8) !Apps {
        return .{
            .arena = arena,
            .io = io,
            .env = env,
            .icons = try .init(arena, io, env),
            .usage_path = if (usage_id) |id| try usagePath(arena, env, id) else "",
        };
    }

    /// Reads the files, the first time. Apart from `init`, so that it can happen while the window opens.
    pub fn load(self: *Apps) !void {
        if (self.entries != null) return;
        self.entries = .empty;
        for (self.icons.app_dirs) |dir| try self.scan(dir);
        if (self.usage_path.len == 0) return;
        const text = std.Io.Dir.cwd().readFileAlloc(self.io, self.usage_path, self.arena, .limited(1024 * 1024)) catch return;
        self.usage = std.json.parseFromSliceLeaky(Usage, self.arena, text, .{}) catch .{};
    }

    /// The first directory with a file of some ID wins, even if that file hides the application.
    fn scan(self: *Apps, path: []const u8) !void {
        var dir = std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var walker = try dir.walk(self.arena);
        defer walker.deinit();
        while (walker.next(self.io) catch null) |file| {
            if (!std.mem.endsWith(u8, file.basename, ".desktop")) continue;
            const id = try self.arena.dupe(u8, file.path);
            std.mem.replaceScalar(u8, id, '/', '-');
            const slot = try self.entries.?.getOrPut(self.arena, id);
            if (slot.found_existing) continue;
            slot.value_ptr.* = .{ .id = id, .name = "", .generic = "", .keywords = "", .icon = "", .exec = "", .path = "", .terminal = false };
            const text = dir.readFileAlloc(self.io, file.path, self.arena, .limited(64 * 1024)) catch continue;
            const entry = parseEntry(id, text, self.env.get("XDG_CURRENT_DESKTOP") orelse "") orelse continue;
            if (self.include) |include| {
                if (!include(entry)) continue;
            }
            if (ini(text, section, "TryExec")) |program| {
                if (program.len > 0 and !self.installed(program)) continue;
            }
            slot.value_ptr.* = entry;
            var actions = std.mem.tokenizeScalar(u8, ini(text, section, "Actions") orelse "", ';');
            while (actions.next()) |name| {
                const action = try parseAction(self.arena, entry, text, name) orelse continue;
                try self.entries.?.put(self.arena, action.id, action);
            }
        }
    }

    fn installed(self: *const Apps, program: []const u8) bool {
        _ = aerogel.utils.findProgram(self.arena, self.io, self.env.get("PATH"), program) catch return false;
        return true;
    }

    /// Null also for one that is hidden.
    pub fn get(self: *const Apps, id: []const u8) ?Entry {
        const entry = (self.entries orelse return null).get(id) orelse return null;
        return if (entry.exec.len > 0) entry else null;
    }

    pub fn launch(self: *Apps, arena: Allocator, id: []const u8) !void {
        const entry = self.get(id) orelse return error.UnknownApplication;
        const argv = try commandLine(arena, entry, self.env.get("TERMINAL") orelse "");
        // Checked here because `env` below starts even if its program isn't there.
        if (!self.installed(argv[0])) return error.ProgramNotFound;
        const command = if (entry.path.len == 0) argv else try std.mem.concat(arena, []const u8, &.{ &.{ "env", "-C", entry.path }, argv });
        try aerogel.utils.spawnDetached(arena, command);
        self.countUse(entry.id) catch |err| std.debug.print("apps: could not save use counts: {t}\n", .{err});
    }

    pub fn countUse(self: *Apps, id: []const u8) !void {
        const slot = try self.usage.map.getOrPut(self.arena, id);
        slot.value_ptr.* = if (slot.found_existing) slot.value_ptr.* +| 1 else 1;

        if (self.usage_path.len == 0) return;
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(self.io, std.fs.path.dirname(self.usage_path).?);
        const text = try std.json.Stringify.valueAlloc(self.arena, self.usage, .{ .whitespace = .indent_2 });
        const new = try std.fmt.allocPrint(self.arena, "{s}.new", .{self.usage_path});
        try cwd.writeFile(self.io, .{ .sub_path = new, .data = text });
        try cwd.rename(new, cwd, self.usage_path, self.io);
    }
};

fn usagePath(arena: Allocator, env: *const Environ, id: []const u8) ![]const u8 {
    const data = env.get("XDG_DATA_HOME") orelse "";
    const base = if (data.len > 0) data else try std.fs.path.join(arena, &.{ env.get("HOME") orelse "/tmp", ".local", "share" });
    return std.fs.path.join(arena, &.{ base, "aerogel", id, "usage.json" });
}

/// Null if the file is not an application to show on this desktop. Points into `text`.
pub fn parseEntry(id: []const u8, text: []const u8, desktops: []const u8) ?Entry {
    if (!std.mem.eql(u8, ini(text, section, "Type") orelse "", "Application")) return null;
    if (isTrue(text, "NoDisplay") or isTrue(text, "Hidden")) return null;
    if (ini(text, section, "OnlyShowIn")) |only| if (!shareItem(only, desktops)) return null;
    if (ini(text, section, "NotShowIn")) |not| if (shareItem(not, desktops)) return null;
    const exec = ini(text, section, "Exec") orelse return null;
    if (exec.len == 0) return null;
    const name = ini(text, section, "Name") orelse return null;
    return .{
        .id = id,
        .name = name,
        .generic = ini(text, section, "GenericName") orelse "",
        .keywords = ini(text, section, "Keywords") orelse "",
        .icon = ini(text, section, "Icon") orelse "",
        .exec = exec,
        .wm_class = ini(text, section, "StartupWMClass") orelse "",
        .path = ini(text, section, "Path") orelse "",
        .terminal = isTrue(text, "Terminal"),
    };
}

/// One of the `Actions` of `app`, whose file is `text`. Null if it has nothing to run. Points into `text`.
pub fn parseAction(arena: Allocator, app: Entry, text: []const u8, action: []const u8) !?Entry {
    const own = try std.fmt.allocPrint(arena, "Desktop Action {s}", .{action});
    const exec = ini(text, own, "Exec") orelse return null;
    if (exec.len == 0) return null;
    return .{
        .id = try std.fmt.allocPrint(arena, "{s}:{s}", .{ app.id, action }),
        .action_of = app.name,
        .name = ini(text, own, "Name") orelse return null,
        .generic = "",
        .keywords = "",
        .icon = ini(text, own, "Icon") orelse app.icon,
        .exec = exec,
        .path = app.path,
        .terminal = app.terminal,
    };
}

fn isTrue(text: []const u8, key: []const u8) bool {
    return std.mem.eql(u8, ini(text, section, key) orelse "", "true");
}

/// Whether a `;` list from the file and `$XDG_CURRENT_DESKTOP`, a `:` list, have a name in common.
fn shareItem(list: []const u8, desktops: []const u8) bool {
    var names = std.mem.tokenizeScalar(u8, list, ';');
    while (names.next()) |name| {
        var current = std.mem.tokenizeScalar(u8, desktops, ':');
        while (current.next()) |desktop| if (std.mem.eql(u8, name, desktop)) return true;
    }
    return false;
}

/// What to run for `entry`, without any files to open.
pub fn commandLine(arena: Allocator, entry: Entry, terminal: []const u8) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    if (entry.terminal) try argv.appendSlice(arena, &.{ if (terminal.len > 0) terminal else "foot", "-e" });
    const own = argv.items.len;
    try splitExec(arena, entry, &argv);
    if (argv.items.len == own) return error.InvalidExec;
    return argv.items;
}

/// Splits `Exec` as the Desktop Entry Specification says: double quotes only, with backslash escapes
/// inside them, and field codes only outside.
fn splitExec(arena: Allocator, entry: Entry, argv: *std.ArrayList([]const u8)) !void {
    const exec = try unescape(arena, entry.exec);
    var arg: std.ArrayList(u8) = .empty;
    var started = false;
    var quoted = false;
    var i: usize = 0;
    while (i < exec.len) : (i += 1) {
        const ch = exec[i];
        if (quoted) {
            if (ch == '"') {
                quoted = false;
            } else if (ch == '\\' and i + 1 < exec.len) {
                i += 1;
                try arg.append(arena, exec[i]);
            } else try arg.append(arena, ch);
        } else switch (ch) {
            '"' => {
                quoted = true;
                started = true;
            },
            ' ', '\t' => {
                if (started) try argv.append(arena, try arg.toOwnedSlice(arena));
                started = false;
            },
            '%' => {
                i += 1;
                switch (if (i < exec.len) exec[i] else return error.InvalidExec) {
                    '%' => try arg.append(arena, '%'),
                    'c' => try arg.appendSlice(arena, entry.name),
                    'i' => {
                        if (entry.icon.len > 0) try argv.appendSlice(arena, &.{ "--icon", entry.icon });
                        continue;
                    },
                    // Files, addresses and codes that are no longer used: nothing to put there.
                    else => continue,
                }
                started = true;
            },
            else => {
                try arg.append(arena, ch);
                started = true;
            },
        }
    }
    if (quoted) return error.InvalidExec;
    if (started) try argv.append(arena, try arg.toOwnedSlice(arena));
}

/// The escapes every string value may have, undone before the quoting is looked at.
fn unescape(arena: Allocator, value: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < value.len) : (i += 1) {
        if (value[i] != '\\' or i + 1 == value.len) {
            try out.append(arena, value[i]);
            continue;
        }
        i += 1;
        switch (value[i]) {
            's' => try out.append(arena, ' '),
            'n' => try out.append(arena, '\n'),
            't' => try out.append(arena, '\t'),
            'r' => try out.append(arena, '\r'),
            '\\' => try out.append(arena, '\\'),
            else => |ch| try out.appendSlice(arena, &.{ '\\', ch }),
        }
    }
    return out.items;
}

const AppInfo = struct { id: []const u8, actionOf: []const u8, name: []const u8, generic: []const u8, keywords: []const u8, uses: u32 };

pub const AppsCap = struct {
    apps: *Apps,
    loop: *aerogel.Tasks = undefined,

    pub const Command = union(enum) {
        list,
        icons: struct { ids: []const []const u8 },
        launch: struct { id: []const u8 },
    };

    /// Reads the applications as soon as the loop runs, while the window opens.
    pub fn start(self: *AppsCap, host: aerogel.CapabilityHost) !void {
        self.loop = host.loop;
        try host.loop.post(self, load);
    }
    pub fn stop(self: *AppsCap) void {
        self.loop.remove(self);
    }

    /// If it fails, the page's `apps.list` tries again and says why.
    fn load(self: *AppsCap) void {
        self.apps.load() catch {};
    }

    pub fn run(self: *AppsCap, arena: Allocator, command: Command) !aerogel.JsonRaw {
        try self.apps.load();
        switch (command) {
            .list => {
                var list: std.ArrayList(AppInfo) = .empty;
                for (self.apps.entries.?.keys()) |id| {
                    const app = self.apps.get(id) orelse continue;
                    try list.append(arena, .{
                        .id = id,
                        .actionOf = app.action_of,
                        .name = app.name,
                        .generic = app.generic,
                        .keywords = app.keywords,
                        .uses = self.apps.usage.map.get(id) orelse 0,
                    });
                }
                return .{ .text = try std.json.Stringify.valueAlloc(arena, list.items, .{}) };
            },
            .icons => |args| {
                var icons: std.json.ArrayHashMap([]const u8) = .{};
                for (args.ids) |id| {
                    const app = self.apps.get(id) orelse continue;
                    const url = self.apps.icons.find(arena, app.icon, "") orelse continue;
                    try icons.map.put(arena, id, url);
                }
                return .{ .text = try std.json.Stringify.valueAlloc(arena, icons, .{}) };
            },
            .launch => |args| {
                try self.apps.launch(arena, args.id);
                return .{ .text = "null" };
            },
        }
    }
};

/// For `Apps.include`: leaves out what Chromium adds to the menu for MiniDesktop's own viewers.
pub fn includeApplication(entry: Entry) bool {
    const name = entry.name;
    const id = entry.id;
    const exec = entry.exec;
    // Chromium can regenerate its shortcuts after the installer has run.
    // These viewers need their own Exec commands to load the app in Aerogel.
    if ((std.mem.eql(u8, name, "Font Viewer") or std.mem.eql(u8, name, "md-image-viewer") or
        std.mem.eql(u8, name, "md-pdf") or std.mem.eql(u8, name, "Screen Recorder") or
        std.mem.eql(u8, name, "Wallpaper")) and
        std.mem.startsWith(u8, id, "chrome-") and
        std.mem.indexOf(u8, exec, "/aerogel/daemon-browser ") != null and
        std.mem.indexOf(u8, exec, " --app-id=") != null) return false;
    return true;
}
