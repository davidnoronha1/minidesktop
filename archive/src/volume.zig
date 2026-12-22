const std = @import("std");
const zutil = @import("zutil.zig");

const c = @import("c");

fn fileExists(path_z: [:0]const u8) bool {
    return c.access(path_z.ptr, c.F_OK) == 0;
}

/// Checks if `s` consists entirely of ASCII digits.
fn allDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }
    return true;
}

fn dirName(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |idx| {
        if (idx == 0) return "/";
        return path[0..idx];
    }
    return ".";
}

fn baseName(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |idx| {
        return path[idx + 1 ..];
    }
    return path;
}

fn joinDirBase(allocator: std.mem.Allocator, dir: []const u8, base: []const u8) ![]u8 {
    if (std.mem.eql(u8, dir, "/")) {
        return std.fmt.allocPrint(allocator, "/{s}", .{base});
    }
    if (std.mem.eql(u8, dir, ".")) {
        return allocator.dupe(u8, base);
    }
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir, base });
}

fn endsWithIgnoreCase(s: []const u8, suffix: []const u8) bool {
    if (s.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(s[s.len - suffix.len ..], suffix);
}

/// Resolves any non-first multivolume path to its first volume path:
///   foo.7z.002       -> foo.7z.001
///   foo.part02.rar   -> foo.part01.rar
///   foo.part2.rar    -> foo.part1.rar
///   foo.z01          -> foo.zip  (if foo.zip exists)
///   foo.r00          -> foo.rar  (if foo.rar exists)
/// Returns an owned slice (always allocated with `allocator`).
pub fn resolveFirstVolume(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const dir = dirName(path);
    const base = baseName(path);

    // 1. Split numeric volumes: *.001, *.002, ...
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        const ext = base[dot + 1 ..];
        if (ext.len >= 3 and allDigits(ext)) {
            const num = std.fmt.parseInt(u64, ext, 10) catch 0;
            if (num > 1) {
                var first_buf: [64]u8 = undefined;
                if (ext.len <= first_buf.len) {
                    @memset(first_buf[0 .. ext.len - 1], '0');
                    first_buf[ext.len - 1] = '1';
                    const first_base = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ base[0..dot], first_buf[0..ext.len] });
                    defer allocator.free(first_base);
                    const cand = try joinDirBase(allocator, dir, first_base);
                    const cand_z = try zutil.dupeZ(allocator, cand);
                    defer allocator.free(cand_z);
                    if (fileExists(cand_z)) return cand;
                    allocator.free(cand);
                }
            }
        }
    }

    // 2. RAR partN.rar: *.part2.rar, *.part02.rar, *.part003.rar
    if (endsWithIgnoreCase(base, ".rar")) {
        const stem = base[0 .. base.len - 4];
        if (std.mem.lastIndexOf(u8, stem, ".part")) |pidx| {
            const digits = stem[pidx + 5 ..];
            if (allDigits(digits)) {
                const num = std.fmt.parseInt(u64, digits, 10) catch 0;
                if (num > 1) {
                    var first_buf: [32]u8 = undefined;
                    if (digits.len <= first_buf.len) {
                        @memset(first_buf[0 .. digits.len - 1], '0');
                        first_buf[digits.len - 1] = '1';
                        const ext = base[base.len - 4 ..];
                        const first_base = try std.fmt.allocPrint(allocator, "{s}.part{s}{s}", .{ stem[0..pidx], first_buf[0..digits.len], ext });
                        defer allocator.free(first_base);
                        const cand = try joinDirBase(allocator, dir, first_base);
                        const cand_z = try zutil.dupeZ(allocator, cand);
                        defer allocator.free(cand_z);
                        if (fileExists(cand_z)) return cand;
                        allocator.free(cand);
                    }
                }
            }
        }
    }

    // 3. Split zip: *.z01, *.z02 -> *.zip
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        const ext = base[dot + 1 ..];
        if (ext.len >= 3 and (ext[0] == 'z' or ext[0] == 'Z') and allDigits(ext[1..])) {
            const first_base = try std.fmt.allocPrint(allocator, "{s}.zip", .{base[0..dot]});
            defer allocator.free(first_base);
            const cand = try joinDirBase(allocator, dir, first_base);
            const cand_z = try zutil.dupeZ(allocator, cand);
            defer allocator.free(cand_z);
            if (fileExists(cand_z)) return cand;
            allocator.free(cand);
        }
        // 4. Old RAR: *.r00, *.r01 -> *.rar
        if (ext.len >= 3 and (ext[0] == 'r' or ext[0] == 'R') and allDigits(ext[1..])) {
            const first_base = try std.fmt.allocPrint(allocator, "{s}.rar", .{base[0..dot]});
            defer allocator.free(first_base);
            const cand = try joinDirBase(allocator, dir, first_base);
            const cand_z = try zutil.dupeZ(allocator, cand);
            defer allocator.free(cand_z);
            if (fileExists(cand_z)) return cand;
            allocator.free(cand);
        }
    }

    return allocator.dupe(u8, path);
}

/// Checks if a `.001` archive is missing its first volume when given `.002`, etc.
/// Returns the expected missing volume name (allocated) or null if ok / not applicable.
pub fn missingFirstVolumeName(allocator: std.mem.Allocator, path: []const u8) !?[]u8 {
    const dir = dirName(path);
    const base = baseName(path);

    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        const ext = base[dot + 1 ..];
        if (ext.len >= 3 and allDigits(ext)) {
            const num = std.fmt.parseInt(u64, ext, 10) catch 0;
            if (num > 1) {
                var first_buf: [64]u8 = undefined;
                if (ext.len <= first_buf.len) {
                    @memset(first_buf[0 .. ext.len - 1], '0');
                    first_buf[ext.len - 1] = '1';
                    const first_base = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ base[0..dot], first_buf[0..ext.len] });
                    const cand = try joinDirBase(allocator, dir, first_base);
                    defer allocator.free(cand);
                    const cand_z = try zutil.dupeZ(allocator, cand);
                    defer allocator.free(cand_z);
                    if (!fileExists(cand_z)) return first_base;
                    allocator.free(first_base);
                }
            }
        }
    }

    if (endsWithIgnoreCase(base, ".rar")) {
        const stem = base[0 .. base.len - 4];
        if (std.mem.lastIndexOf(u8, stem, ".part")) |pidx| {
            const digits = stem[pidx + 5 ..];
            if (allDigits(digits)) {
                const num = std.fmt.parseInt(u64, digits, 10) catch 0;
                if (num > 1) {
                    var first_buf: [32]u8 = undefined;
                    if (digits.len <= first_buf.len) {
                        @memset(first_buf[0 .. digits.len - 1], '0');
                        first_buf[digits.len - 1] = '1';
                        const ext = base[base.len - 4 ..];
                        const first_base = try std.fmt.allocPrint(allocator, "{s}.part{s}{s}", .{ stem[0..pidx], first_buf[0..digits.len], ext });
                        const cand = try joinDirBase(allocator, dir, first_base);
                        defer allocator.free(cand);
                        const cand_z = try zutil.dupeZ(allocator, cand);
                        defer allocator.free(cand_z);
                        if (!fileExists(cand_z)) return first_base;
                        allocator.free(first_base);
                    }
                }
            }
        }
    }
    return null;
}

/// Checks a `.001` sequence for gaps (e.g. `.001` and `.003` exist, `.002` missing).
/// Returns the missing volume basename if a gap is found, else null.
pub fn checkSplitGap(allocator: std.mem.Allocator, first_path: []const u8) !?[]u8 {
    const dir = dirName(first_path);
    const base = baseName(first_path);

    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        const ext = base[dot + 1 ..];
        if (ext.len >= 3 and allDigits(ext)) {
            const num = std.fmt.parseInt(u64, ext, 10) catch 0;
            if (num == 1) {
                var i: u64 = 2;
                var seen_gap = false;
                var first_gap: ?[]u8 = null;
                errdefer if (first_gap) |g| allocator.free(g);
                // Check up to 10 consecutive missing after last found (bounded scan up to 999)
                var consecutive_missing: usize = 0;
                while (i <= 999 and consecutive_missing < 8) : (i += 1) {
                    const vol_base = try std.fmt.allocPrint(allocator, "{s}.{d:0>3}", .{ base[0..dot], i });
                    const vol_path = try joinDirBase(allocator, dir, vol_base);
                    defer allocator.free(vol_path);
                    const vol_z = try zutil.dupeZ(allocator, vol_path);
                    defer allocator.free(vol_z);
                    if (fileExists(vol_z)) {
                        allocator.free(vol_base);
                        if (seen_gap) {
                            return first_gap;
                        }
                        consecutive_missing = 0;
                    } else {
                        if (!seen_gap) {
                            seen_gap = true;
                            first_gap = vol_base;
                        } else {
                            allocator.free(vol_base);
                        }
                        consecutive_missing += 1;
                    }
                }
                if (first_gap) |g| allocator.free(g);
            }
        }
    }
    return null;
}

/// Resolves each path to its first volume and removes duplicates while preserving order.
pub fn deduplicateSelection(allocator: std.mem.Allocator, paths: []const []const u8) ![][]u8 {
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |it| allocator.free(it);
        out.deinit(allocator);
    }

    for (paths) |p| {
        const first = try resolveFirstVolume(allocator, p);
        var dup = false;
        for (out.items) |existing| {
            if (std.mem.eql(u8, existing, first)) {
                dup = true;
                break;
            }
        }
        if (dup) {
            allocator.free(first);
        } else {
            try out.append(allocator, first);
        }
    }
    return try out.toOwnedSlice(allocator);
}

/// Strips archive extensions to derive a clean folder name for smart extraction.
pub fn archiveStem(path: []const u8) []const u8 {
    var base = baseName(path);
    // Strip .001 if split
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        if (base[dot + 1 ..].len >= 3 and allDigits(base[dot + 1 ..])) {
            base = base[0..dot];
        }
    }
    // Double tar extensions
    const double_exts = [_][]const u8{
        ".tar.gz", ".tar.xz", ".tar.bz2", ".tar.zst", ".tar.lzma", ".tar.z",
        ".part1.rar", ".part01.rar", ".part001.rar",
    };
    for (double_exts) |ext| {
        if (endsWithIgnoreCase(base, ext)) return base[0 .. base.len - ext.len];
    }
    // Single extension
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| {
        if (dot > 0) return base[0..dot];
    }
    return base;
}

test "volume stem and dedup" {
    try std.testing.expectEqualStrings("foo", archiveStem("/tmp/foo.tar.gz"));
    try std.testing.expectEqualStrings("bar", archiveStem("/tmp/bar.7z.001"));
    try std.testing.expectEqualStrings("baz", archiveStem("/tmp/baz.zip"));
    try std.testing.expectEqualStrings("qux", archiveStem("/tmp/qux.tgz"));
    try std.testing.expectEqualStrings("my.file", archiveStem("/tmp/my.file.7z"));
}
