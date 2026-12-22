const std = @import("std");
const Allocator = std.mem.Allocator;
const fs_ops = @import("fs_ops.zig");

fn stringify(allocator: Allocator, value: anytype) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, value, .{});
}

fn errorJson(allocator: Allocator, msg: []const u8) ![]u8 {
    return stringify(allocator, .{ .ok = false, .@"error" = msg });
}

const ListReq = struct {
    path: []const u8 = "",
    show_hidden: bool = false,
};

const PathReq = struct {
    path: []const u8 = "",
};

/// Handle `list_dir` bridge call: input JSON `{path, show_hidden}`,
/// output JSON `{ok, path, parent, entries:[{name,kind,size,mtime_ms,hidden}]}`.
pub fn listDirJson(allocator: Allocator, io: std.Io, input: []const u8) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const req = std.json.parseFromSliceLeaky(ListReq, arena, input, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return errorJson(allocator, "invalid list_dir request");

    var listing = fs_ops.listDir(arena, io, req.path, req.show_hidden) catch |err| {
        return errorJson(allocator, @errorName(err));
    };
    defer listing.deinit(arena);

    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try s.beginObject();
    try s.objectField("ok");
    try s.write(true);
    try s.objectField("path");
    try s.write(listing.path);
    try s.objectField("parent");
    if (listing.parent) |p| try s.write(p) else try s.write(null);
    try s.objectField("entries");
    try s.beginArray();
    for (listing.entries) |e| {
        try s.beginObject();
        try s.objectField("name");
        try s.write(e.name);
        try s.objectField("kind");
        try s.write(e.kind.toString());
        try s.objectField("size");
        try s.write(e.size);
        try s.objectField("mtime_ms");
        try s.write(e.mtime_ms);
        try s.objectField("hidden");
        try s.write(e.hidden);
        try s.endObject();
    }
    try s.endArray();
    try s.endObject();
    return out.toOwnedSlice();
}

/// Handle `stat` bridge call: input `{path}`, output `{ok, exists, kind, size, mtime_ms}`.
pub fn statJson(allocator: Allocator, io: std.Io, input: []const u8) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const req = std.json.parseFromSliceLeaky(PathReq, arena, input, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return errorJson(allocator, "invalid stat request");

    var info = fs_ops.statPath(arena, io, req.path) catch |err| {
        return errorJson(allocator, @errorName(err));
    };
    defer info.deinit(arena);

    return stringify(allocator, .{
        .ok = true,
        .exists = info.exists,
        .kind = info.kind.toString(),
        .size = info.size,
        .mtime_ms = info.mtime_ms,
    });
}

/// Handle `home_dir` bridge call: output `{ok, path}`.
pub fn homeDirJson(allocator: Allocator, environ: *const std.process.Environ.Map) ![]u8 {
    const home = fs_ops.homeDir(allocator, environ) catch return errorJson(allocator, "OutOfMemory");
    defer allocator.free(home);
    return stringify(allocator, .{ .ok = true, .path = home });
}

/// Handle `mkdir` bridge call: input `{path}`, output `{ok}` or `{ok:false,error}`.
pub fn mkdirJson(allocator: Allocator, io: std.Io, input: []const u8) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const req = std.json.parseFromSliceLeaky(PathReq, arena, input, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return errorJson(allocator, "invalid mkdir request");

    fs_ops.makeDir(io, req.path) catch |err| {
        return errorJson(allocator, @errorName(err));
    };
    return stringify(allocator, .{ .ok = true });
}

// ---------------------------------------------------------------------------
// Unit tests for the web file-browser natives
// ---------------------------------------------------------------------------

test "fs_rpc: list_dir, stat, mkdir round-trips" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_z = try tmp.dir.realPathFileAlloc(io, ".", alloc);
    defer alloc.free(base_z);
    try tmp.dir.createDir(io, "sub", .default_dir);
    {
        var f = try tmp.dir.createFile(io, "hello.txt", .{});
        defer f.close(io);
        try f.writeStreamingAll(io, "abc");
    }
    {
        var f = try tmp.dir.createFile(io, ".secret", .{});
        defer f.close(io);
        try f.writeStreamingAll(io, "x");
    }

    // list_dir visible
    const req = try std.fmt.allocPrint(alloc, "{{\"path\":\"{s}\",\"show_hidden\":false}}", .{base_z});
    defer alloc.free(req);
    const out = try listDirJson(alloc, io, req);
    defer alloc.free(out);

    const ParsedList = struct {
        ok: bool,
        path: []const u8,
        parent: ?[]const u8,
        entries: []struct {
            name: []const u8,
            kind: []const u8,
            size: u64,
            hidden: bool,
        },
    };
    var parsed = try std.json.parseFromSlice(ParsedList, alloc, out, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try std.testing.expect(parsed.value.ok);
    try std.testing.expectEqualStrings(base_z, parsed.value.path);
    try std.testing.expect(parsed.value.parent != null);
    try std.testing.expectEqual(@as(usize, 2), parsed.value.entries.len);
    try std.testing.expectEqualStrings("sub", parsed.value.entries[0].name);
    try std.testing.expectEqualStrings("directory", parsed.value.entries[0].kind);
    try std.testing.expectEqualStrings("hello.txt", parsed.value.entries[1].name);
    try std.testing.expectEqual(@as(u64, 3), parsed.value.entries[1].size);

    // list_dir with hidden
    const req_hidden = try std.fmt.allocPrint(alloc, "{{\"path\":\"{s}\",\"show_hidden\":true}}", .{base_z});
    defer alloc.free(req_hidden);
    const out_hidden = try listDirJson(alloc, io, req_hidden);
    defer alloc.free(out_hidden);
    var parsed_hidden = try std.json.parseFromSlice(ParsedList, alloc, out_hidden, .{ .ignore_unknown_fields = true });
    defer parsed_hidden.deinit();
    try std.testing.expectEqual(@as(usize, 3), parsed_hidden.value.entries.len);

    // stat existing + missing
    const file_path = try std.fs.path.join(alloc, &.{ base_z, "hello.txt" });
    defer alloc.free(file_path);
    const stat_req = try std.fmt.allocPrint(alloc, "{{\"path\":\"{s}\"}}", .{file_path});
    defer alloc.free(stat_req);
    const stat_out = try statJson(alloc, io, stat_req);
    defer alloc.free(stat_out);
    const ParsedStat = struct { ok: bool, exists: bool, kind: []const u8, size: u64 };
    var stat_parsed = try std.json.parseFromSlice(ParsedStat, alloc, stat_out, .{ .ignore_unknown_fields = true });
    defer stat_parsed.deinit();
    try std.testing.expect(stat_parsed.value.ok);
    try std.testing.expect(stat_parsed.value.exists);
    try std.testing.expectEqualStrings("file", stat_parsed.value.kind);
    try std.testing.expectEqual(@as(u64, 3), stat_parsed.value.size);

    const missing_req = try std.fmt.allocPrint(alloc, "{{\"path\":\"{s}/nope\"}}", .{base_z});
    defer alloc.free(missing_req);
    const missing_out = try statJson(alloc, io, missing_req);
    defer alloc.free(missing_out);
    var missing_parsed = try std.json.parseFromSlice(ParsedStat, alloc, missing_out, .{ .ignore_unknown_fields = true });
    defer missing_parsed.deinit();
    try std.testing.expect(missing_parsed.value.ok);
    try std.testing.expect(!missing_parsed.value.exists);

    // mkdir new folder then stat it
    const new_dir = try std.fs.path.join(alloc, &.{ base_z, "created" });
    defer alloc.free(new_dir);
    const mkdir_req = try std.fmt.allocPrint(alloc, "{{\"path\":\"{s}\"}}", .{new_dir});
    defer alloc.free(mkdir_req);
    const mkdir_out = try mkdirJson(alloc, io, mkdir_req);
    defer alloc.free(mkdir_out);
    var mkdir_parsed = try std.json.parseFromSlice(struct { ok: bool }, alloc, mkdir_out, .{ .ignore_unknown_fields = true });
    defer mkdir_parsed.deinit();
    try std.testing.expect(mkdir_parsed.value.ok);

    const stat_dir_out = try statJson(alloc, io, mkdir_req);
    defer alloc.free(stat_dir_out);
    var stat_dir_parsed = try std.json.parseFromSlice(ParsedStat, alloc, stat_dir_out, .{ .ignore_unknown_fields = true });
    defer stat_dir_parsed.deinit();
    try std.testing.expect(stat_dir_parsed.value.exists);
    try std.testing.expectEqualStrings("directory", stat_dir_parsed.value.kind);

    // mkdir on existing path returns ok:false
    const dup_out = try mkdirJson(alloc, io, mkdir_req);
    defer alloc.free(dup_out);
    var dup_parsed = try std.json.parseFromSlice(struct { ok: bool, @"error": ?[]const u8 = null }, alloc, dup_out, .{ .ignore_unknown_fields = true });
    defer dup_parsed.deinit();
    try std.testing.expect(!dup_parsed.value.ok);
}

test "fs_rpc: home_dir respects HOME" {
    const alloc = std.testing.allocator;
    var env = std.process.Environ.Map.init(alloc);
    defer env.deinit();
    try env.put("HOME", "/home/tester");

    const out = try homeDirJson(alloc, &env);
    defer alloc.free(out);
    var parsed = try std.json.parseFromSlice(struct { ok: bool, path: []const u8 }, alloc, out, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try std.testing.expect(parsed.value.ok);
    try std.testing.expectEqualStrings("/home/tester", parsed.value.path);
}

test "fs_rpc: invalid input and fs errors return ok:false" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    const bad = try listDirJson(alloc, io, "not json");
    defer alloc.free(bad);
    var p1 = try std.json.parseFromSlice(struct { ok: bool }, alloc, bad, .{ .ignore_unknown_fields = true });
    defer p1.deinit();
    try std.testing.expect(!p1.value.ok);

    const missing = try statJson(alloc, io, "{\"path\":\"/definitely/does/not/exist/md-dialog-test\"}");
    defer alloc.free(missing);
    var p2 = try std.json.parseFromSlice(struct { ok: bool, exists: bool }, alloc, missing, .{ .ignore_unknown_fields = true });
    defer p2.deinit();
    try std.testing.expect(p2.value.ok);
    try std.testing.expect(!p2.value.exists);

    const bad_mkdir = try mkdirJson(alloc, io, "{\"path\":\"\"}");
    defer alloc.free(bad_mkdir);
    var p3 = try std.json.parseFromSlice(struct { ok: bool }, alloc, bad_mkdir, .{ .ignore_unknown_fields = true });
    defer p3.deinit();
    try std.testing.expect(!p3.value.ok);
}
