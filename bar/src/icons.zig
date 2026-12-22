const std = @import("std");
const Allocator = std.mem.Allocator;

const max_icon_bytes: usize = 256 * 1024;

pub const IconCache = struct {
    allocator: Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    cache: std.StringHashMap(?[]u8),
    app_dirs: [][]u8,
    icon_dirs: [][]u8,
    themes: [][]u8,

    pub fn init(allocator: Allocator, io: std.Io, env: *const std.process.Environ.Map) !*IconCache {
        const self = try allocator.create(IconCache);
        errdefer allocator.destroy(self);

        var data_bases: std.ArrayList([]u8) = .empty;
        defer {
            for (data_bases.items) |d| allocator.free(d);
            data_bases.deinit(allocator);
        }

        if (env.get("XDG_DATA_HOME")) |xdg| {
            if (xdg.len > 0) try data_bases.append(allocator, try allocator.dupe(u8, xdg));
        } else if (env.get("HOME")) |home| {
            if (home.len > 0) {
                try data_bases.append(allocator, try std.fs.path.join(allocator, &.{ home, ".local", "share" }));
            }
        }

        const xdg_dirs = if (env.get("XDG_DATA_DIRS")) |v|
            (if (v.len > 0) v else "/usr/local/share:/usr/share")
        else
            "/usr/local/share:/usr/share";
        var it = std.mem.splitScalar(u8, xdg_dirs, ':');
        while (it.next()) |dir| {
            if (dir.len > 0) try data_bases.append(allocator, try allocator.dupe(u8, dir));
        }

        var app_dirs: std.ArrayList([]u8) = .empty;
        errdefer {
            for (app_dirs.items) |d| allocator.free(d);
            app_dirs.deinit(allocator);
        }
        var icon_dirs: std.ArrayList([]u8) = .empty;
        errdefer {
            for (icon_dirs.items) |d| allocator.free(d);
            icon_dirs.deinit(allocator);
        }
        for (data_bases.items) |base| {
            try app_dirs.append(allocator, try std.fs.path.join(allocator, &.{ base, "applications" }));
            try icon_dirs.append(allocator, try std.fs.path.join(allocator, &.{ base, "icons" }));
        }
        try icon_dirs.append(allocator, try allocator.dupe(u8, "/usr/share/pixmaps"));

        var themes: std.ArrayList([]u8) = .empty;
        errdefer {
            for (themes.items) |t| allocator.free(t);
            themes.deinit(allocator);
        }
        // Check user's GTK 3 icon theme if configured.
        if (detectGtkIconTheme(allocator, io, env)) |t| {
            try themes.append(allocator, t);
        }
        for ([_][]const u8{ "Papirus", "Papirus-Dark", "Adwaita", "breeze", "breeze-dark", "Yaru", "hicolor" }) |t| {
            if (!containsStr(themes.items, t)) {
                try themes.append(allocator, try allocator.dupe(u8, t));
            }
        }

        self.* = .{
            .allocator = allocator,
            .io = io,
            .cache = std.StringHashMap(?[]u8).init(allocator),
            .app_dirs = try app_dirs.toOwnedSlice(allocator),
            .icon_dirs = try icon_dirs.toOwnedSlice(allocator),
            .themes = try themes.toOwnedSlice(allocator),
        };
        return self;
    }

    pub fn deinit(self: *IconCache) void {
        var it = self.cache.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            if (entry.value_ptr.*) |val| self.allocator.free(val);
        }
        self.cache.deinit();
        for (self.app_dirs) |d| self.allocator.free(d);
        self.allocator.free(self.app_dirs);
        for (self.icon_dirs) |d| self.allocator.free(d);
        self.allocator.free(self.icon_dirs);
        for (self.themes) |t| self.allocator.free(t);
        self.allocator.free(self.themes);
        self.allocator.destroy(self);
    }

    /// Resolve `app_id` to a `data:` URL (caller owns returned slice).
    pub fn resolve(self: *IconCache, allocator: Allocator, app_id: []const u8) ?[]u8 {
        if (app_id.len == 0) return null;

        self.mutex.lock(self.io) catch return null;
        if (self.cache.get(app_id)) |cached| {
            const copy = if (cached) |c| allocator.dupe(u8, c) catch null else null;
            self.mutex.unlock(self.io);
            return copy;
        }
        self.mutex.unlock(self.io);

        const resolved = self.lookupUncached(app_id);

        self.mutex.lock(self.io) catch {
            return if (resolved) |r| blk: {
                defer self.allocator.free(r);
                break :blk allocator.dupe(u8, r) catch null;
            } else null;
        };
        defer self.mutex.unlock(self.io);
        if (self.cache.get(app_id)) |existing| {
            if (resolved) |r| self.allocator.free(r);
            return if (existing) |c| allocator.dupe(u8, c) catch null else null;
        }
        const key_dup = self.allocator.dupe(u8, app_id) catch {
            if (resolved) |r| self.allocator.free(r);
            return null;
        };
        self.cache.put(key_dup, resolved) catch {
            self.allocator.free(key_dup);
            if (resolved) |r| self.allocator.free(r);
            return null;
        };
        return if (resolved) |r| allocator.dupe(u8, r) catch null else null;
    }

    fn lookupUncached(self: *IconCache, app_id: []const u8) ?[]u8 {
        const icon_name = self.findDesktopIcon(app_id) orelse self.allocator.dupe(u8, app_id) catch return null;
        defer self.allocator.free(icon_name);

        if (std.fs.path.isAbsolute(icon_name)) {
            return loadIconDataUrl(self.allocator, self.io, icon_name);
        }

        if (self.findThemeIconPath(icon_name)) |path| {
            defer self.allocator.free(path);
            return loadIconDataUrl(self.allocator, self.io, path);
        }

        // If .desktop gave an icon name that wasn't found, also try app_id itself.
        if (!std.mem.eql(u8, icon_name, app_id)) {
            if (self.findThemeIconPath(app_id)) |path| {
                defer self.allocator.free(path);
                return loadIconDataUrl(self.allocator, self.io, path);
            }
        }
        return null;
    }

    fn findDesktopIcon(self: *IconCache, app_id: []const u8) ?[]u8 {
        // Fast path: `<app_id>.desktop` and lowercase variant.
        const exact_name = std.fmt.allocPrint(self.allocator, "{s}.desktop", .{app_id}) catch return null;
        defer self.allocator.free(exact_name);
        const lower_name = std.ascii.allocLowerString(self.allocator, exact_name) catch null;
        defer if (lower_name) |ln| self.allocator.free(ln);

        for (self.app_dirs) |dir| {
            const p1 = std.fs.path.join(self.allocator, &.{ dir, exact_name }) catch continue;
            defer self.allocator.free(p1);
            if (readIconFromDesktopFile(self.allocator, self.io, p1)) |ic| return ic;

            if (lower_name) |ln| {
                if (!std.mem.eql(u8, ln, exact_name)) {
                    const p2 = std.fs.path.join(self.allocator, &.{ dir, ln }) catch continue;
                    defer self.allocator.free(p2);
                    if (readIconFromDesktopFile(self.allocator, self.io, p2)) |ic| return ic;
                }
            }
        }

        // Slow path: scan .desktop files for StartupWMClass=<app_id>.
        for (self.app_dirs) |dir_path| {
            var dir = std.Io.Dir.openDirAbsolute(self.io, dir_path, .{ .iterate = true }) catch continue;
            defer dir.close(self.io);
            var it = dir.iterate();
            while (it.next(self.io) catch null) |entry| {
                if (entry.kind != .file and entry.kind != .sym_link) continue;
                if (!std.mem.endsWith(u8, entry.name, ".desktop")) continue;
                const full = std.fs.path.join(self.allocator, &.{ dir_path, entry.name }) catch continue;
                defer self.allocator.free(full);
                const text = readFileLimited(self.allocator, self.io, full, 64 * 1024) orelse continue;
                defer self.allocator.free(text);
                if (parseDesktopEntry(text, app_id)) |ic| {
                    return self.allocator.dupe(u8, ic) catch null;
                }
            }
        }

        return null;
    }

    fn findThemeIconPath(self: *IconCache, icon_name: []const u8) ?[]u8 {
        const subdirs = [_][]const u8{
            "scalable/apps",
            "48x48/apps",
            "32x32/apps",
            "24x24/apps",
            "22x22/apps",
            "64x64/apps",
            "128x128/apps",
            "256x256/apps",
            "16x16/apps",
            "scalable/categories",
            "scalable/status",
            "48x48/status",
            "32x32/status",
            "24x24/status",
            "22x22/status",
            "scalable/devices",
            "48x48/devices",
        };
        const exts = [_][]const u8{ ".svg", ".png" };

        for (self.themes) |theme| {
            for (self.icon_dirs) |base| {
                if (std.mem.endsWith(u8, base, "/pixmaps")) continue;
                for (subdirs) |sub| {
                    for (exts) |ext| {
                        const filename = std.fmt.allocPrint(self.allocator, "{s}{s}", .{ icon_name, ext }) catch continue;
                        defer self.allocator.free(filename);
                        const path = std.fs.path.join(self.allocator, &.{ base, theme, sub, filename }) catch continue;
                        if (fileExists(self.io, path)) return path;
                        self.allocator.free(path);
                    }
                }
            }
        }

        // Fallback: /usr/share/pixmaps/<name>.{svg,png}
        for (exts) |ext| {
            const filename = std.fmt.allocPrint(self.allocator, "{s}{s}", .{ icon_name, ext }) catch continue;
            defer self.allocator.free(filename);
            const path = std.fs.path.join(self.allocator, &.{ "/usr/share/pixmaps", filename }) catch continue;
            if (fileExists(self.io, path)) return path;
            self.allocator.free(path);
        }

        // Also allow icon_name already having an extension in pixmaps.
        const direct_pixmap = std.fs.path.join(self.allocator, &.{ "/usr/share/pixmaps", icon_name }) catch return null;
        if (fileExists(self.io, direct_pixmap)) return direct_pixmap;
        self.allocator.free(direct_pixmap);

        return null;
    }
};

fn containsStr(list: []const []u8, needle: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

fn fileExists(io: std.Io, path: []const u8) bool {
    const f = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return false;
    f.close(io);
    return true;
}

fn readFileLimited(allocator: Allocator, io: std.Io, path: []const u8, max_bytes: usize) ?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_bytes)) catch null;
}

fn detectGtkIconTheme(allocator: Allocator, io: std.Io, env: *const std.process.Environ.Map) ?[]u8 {
    const cfg_path = if (env.get("XDG_CONFIG_HOME")) |c|
        (if (c.len > 0) std.fs.path.join(allocator, &.{ c, "gtk-3.0", "settings.ini" }) catch return null else return null)
    else blk: {
        const home = env.get("HOME") orelse return null;
        break :blk std.fs.path.join(allocator, &.{ home, ".config", "gtk-3.0", "settings.ini" }) catch return null;
    };
    defer allocator.free(cfg_path);

    const text = readFileLimited(allocator, io, cfg_path, 16 * 1024) orelse return null;
    defer allocator.free(text);
    const val = parseIniValue(text, "Settings", "gtk-icon-theme-name") orelse return null;
    if (val.len == 0) return null;
    return allocator.dupe(u8, val) catch null;
}

pub fn parseIniValue(text: []const u8, section: []const u8, key: []const u8) ?[]const u8 {
    var in_section = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[' and line[line.len - 1] == ']') {
            in_section = std.mem.eql(u8, line[1 .. line.len - 1], section);
            continue;
        }
        if (!in_section) continue;
        if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
            const k = std.mem.trim(u8, line[0..eq], " \t");
            if (std.mem.eql(u8, k, key)) {
                return std.mem.trim(u8, line[eq + 1 ..], " \t");
            }
        }
    }
    return null;
}

fn readIconFromDesktopFile(allocator: Allocator, io: std.Io, path: []const u8) ?[]u8 {
    const text = readFileLimited(allocator, io, path, 64 * 1024) orelse return null;
    defer allocator.free(text);
    const icon = parseIniValue(text, "Desktop Entry", "Icon") orelse return null;
    if (icon.len == 0) return null;
    return allocator.dupe(u8, icon) catch null;
}

/// If `text` has StartupWMClass matching `app_id` (case-insensitive), return its Icon= slice.
pub fn parseDesktopEntry(text: []const u8, app_id: []const u8) ?[]const u8 {
    const wm_class = parseIniValue(text, "Desktop Entry", "StartupWMClass") orelse return null;
    if (!std.ascii.eqlIgnoreCase(wm_class, app_id)) return null;
    const icon = parseIniValue(text, "Desktop Entry", "Icon") orelse return null;
    return if (icon.len > 0) icon else null;
}

pub fn mimeForIconPath(path: []const u8) ?[]const u8 {
    if (std.ascii.endsWithIgnoreCase(path, ".svg")) return "image/svg+xml";
    if (std.ascii.endsWithIgnoreCase(path, ".png")) return "image/png";
    if (std.ascii.endsWithIgnoreCase(path, ".jpg") or std.ascii.endsWithIgnoreCase(path, ".jpeg")) return "image/jpeg";
    if (std.ascii.endsWithIgnoreCase(path, ".webp")) return "image/webp";
    return null;
}

pub fn encodeDataUrl(allocator: Allocator, mime: []const u8, bytes: []const u8) ![]u8 {
    const enc = std.base64.standard.Encoder;
    const b64_len = enc.calcSize(bytes.len);
    const prefix = try std.fmt.allocPrint(allocator, "data:{s};base64,", .{mime});
    defer allocator.free(prefix);
    const out = try allocator.alloc(u8, prefix.len + b64_len);
    @memcpy(out[0..prefix.len], prefix);
    _ = enc.encode(out[prefix.len..], bytes);
    return out;
}

fn loadIconDataUrl(allocator: Allocator, io: std.Io, path: []const u8) ?[]u8 {
    const mime = mimeForIconPath(path) orelse return null;
    const bytes = readFileLimited(allocator, io, path, max_icon_bytes) orelse return null;
    defer allocator.free(bytes);
    if (bytes.len == 0) return null;
    return encodeDataUrl(allocator, mime, bytes) catch null;
}

test "parseDesktopEntry matches StartupWMClass case-insensitively" {
    const desktop =
        \\[Desktop Entry]
        \\Name=Zed
        \\StartupWMClass=dev.zed.Zed
        \\Icon=zed
        \\
        \\[Desktop Action New]
        \\Icon=other
        \\
    ;
    try std.testing.expectEqualStrings("zed", parseDesktopEntry(desktop, "dev.zed.zed").?);
    try std.testing.expect(parseDesktopEntry(desktop, "foot") == null);
    try std.testing.expectEqualStrings("zed", parseIniValue(desktop, "Desktop Entry", "Icon").?);
}

test "encodeDataUrl encodes SVG" {
    const url = try encodeDataUrl(std.testing.allocator, "image/svg+xml", "<svg/>");
    defer std.testing.allocator.free(url);
    try std.testing.expectEqualStrings("data:image/svg+xml;base64,PHN2Zy8+", url);
}
