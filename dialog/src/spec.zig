const std = @import("std");
const Allocator = std.mem.Allocator;

pub const ExitCode = enum(u8) {
    ok = 0,
    cancel = 1,
    timeout = 5,
    err = 255,
};

pub const Mode = enum {
    password,
    entry,
    question,
    info,
    warning,
    err,
    progress,
    file_selection,
    forms,

    pub fn flagName(self: Mode) []const u8 {
        return switch (self) {
            .password => "--password",
            .entry => "--entry",
            .question => "--question",
            .info => "--info",
            .warning => "--warning",
            .err => "--error",
            .progress => "--progress",
            .file_selection => "--file-selection",
            .forms => "--forms",
        };
    }

    pub fn defaultTitle(self: Mode) []const u8 {
        return switch (self) {
            .password => "Password",
            .entry => "Add a new entry",
            .question => "Question",
            .info => "Information",
            .warning => "Warning",
            .err => "Error",
            .progress => "Progress",
            .file_selection => "Select a file",
            .forms => "Add a new entry",
        };
    }
};

pub const FormFieldKind = enum {
    entry,
    password,
    combo,
};

pub const FormField = struct {
    kind: FormFieldKind,
    label: []const u8,
    combo_values: []const []const u8 = &.{},
};

pub const DialogSpec = struct {
    mode: Mode,

    // Common options
    title: ?[]const u8 = null,
    text: ?[]const u8 = null,
    width: ?i32 = null,
    height: ?i32 = null,
    timeout: ?u32 = null,

    // --entry
    entry_text: ?[]const u8 = null,
    hide_text: bool = false,

    // --question
    ok_label: ?[]const u8 = null,
    cancel_label: ?[]const u8 = null,

    // --progress
    percentage: u8 = 0,
    pulsate: bool = false,
    auto_close: bool = false,
    no_cancel: bool = false,

    // --file-selection
    directory: bool = false,
    save: bool = false,
    multiple: bool = false,
    filename: ?[]const u8 = null,
    confirm_overwrite: bool = false,

    // --file-selection / --forms
    separator: []const u8 = "|",

    // --forms
    form_fields: []const FormField = &.{},

    /// The window's size: `--width` and `--height`, else what the mode's content needs.
    pub fn windowSize(self: DialogSpec) struct { width: i32, height: i32 } {
        const width: i32 = switch (self.mode) {
            .file_selection => 680,
            .forms => 440,
            .progress => 400,
            else => 380,
        };
        const height: i32 = switch (self.mode) {
            .file_selection => 520,
            .forms => @intCast(@min(580, 180 + self.form_fields.len * 46)),
            .entry, .password => 215,
            .progress => 195,
            else => 205,
        };
        // 0 is as good as not given.
        const asked_width = self.width orelse 0;
        const asked_height = self.height orelse 0;
        return .{
            .width = if (asked_width > 0) asked_width else width,
            .height = if (asked_height > 0) asked_height else height,
        };
    }

    pub fn hasSensitiveOutput(self: *const DialogSpec) bool {
        return switch (self.mode) {
            .password => true,
            .entry => self.hide_text,
            .forms => for (self.form_fields) |field| {
                if (field.kind == .password) break true;
            } else false,
            else => false,
        };
    }
};

pub const ParseResult = union(enum) {
    spec: DialogSpec,
    help,
    err: []const u8,
};

/// Every option that is not a mode flag or --help.
const Option = enum {
    @"--no-markup",
    @"--hide-text",
    @"--pulsate",
    @"--auto-close",
    @"--no-cancel",
    @"--directory",
    @"--save",
    @"--multiple",
    @"--confirm-overwrite",
    @"--frontend",
    @"--title",
    @"--text",
    @"--width",
    @"--height",
    @"--timeout",
    @"--entry-text",
    @"--ok-label",
    @"--cancel-label",
    @"--percentage",
    @"--filename",
    @"--separator",
    @"--add-entry",
    @"--add-password",
    @"--add-combo",
    @"--combo-values",
};

const bad_int = "invalid integer for {s}: {s}";
const no_value = "option {s} does not take a value";

fn fail(arena: Allocator, comptime fmt: []const u8, args: anytype) !ParseResult {
    return .{ .err = try std.fmt.allocPrint(arena, fmt, args) };
}

/// The strings in the returned spec point into `args` or `arena`.
pub fn parseArgs(arena: Allocator, args: []const []const u8) !ParseResult {
    var mode: ?Mode = null;
    // `.mode` is set once all arguments have been read.
    var out: DialogSpec = .{ .mode = undefined };
    var percentage: ?u8 = null;
    var separator: ?[]const u8 = null;
    var fields: std.ArrayList(FormField) = .empty;
    var combo_value_specs: std.ArrayList([]const u8) = .empty;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return .help;
        }
        if (!std.mem.startsWith(u8, arg, "--")) return fail(arena, "unknown option: {s}", .{arg});

        // Split `--name=value` if present.
        var name: []const u8 = arg;
        var inline_val: ?[]const u8 = null;
        if (std.mem.indexOfScalar(u8, arg, '=')) |eq| {
            name = arg[0..eq];
            inline_val = arg[eq + 1 ..];
        }

        // Mode flags (take no value)
        const named_mode: ?Mode = for (std.enums.values(Mode)) |m| {
            if (std.mem.eql(u8, name, m.flagName())) break m;
        } else null;
        if (named_mode) |m| {
            if (inline_val != null) return fail(arena, no_value, .{name});
            if (mode) |existing| return fail(arena, "conflicting dialog modes: {s} and {s}", .{ existing.flagName(), name });
            mode = m;
            continue;
        }

        const option = std.meta.stringToEnum(Option, name) orelse return fail(arena, "unknown option: {s}", .{name});

        // Boolean flags (take no value)
        const flag: ?*bool = switch (option) {
            .@"--hide-text" => &out.hide_text,
            .@"--pulsate" => &out.pulsate,
            .@"--auto-close" => &out.auto_close,
            .@"--no-cancel" => &out.no_cancel,
            .@"--directory" => &out.directory,
            .@"--save" => &out.save,
            .@"--multiple" => &out.multiple,
            .@"--confirm-overwrite" => &out.confirm_overwrite,
            else => null,
        };
        // --no-markup is accepted for zenity compatibility: markup is always off.
        if (flag != null or option == .@"--no-markup") {
            if (inline_val != null) return fail(arena, no_value, .{name});
            if (flag) |f| f.* = true;
            continue;
        }

        const value = inline_val orelse blk: {
            if (i + 1 >= args.len) return fail(arena, "option {s} requires a value", .{name});
            i += 1;
            break :blk args[i];
        };
        switch (option) {
            // There is one frontend now; the values that used to pick one are still accepted.
            .@"--frontend" => _ = std.meta.stringToEnum(enum { gtk, web, auto }, value) orelse
                return fail(arena, "invalid value for --frontend: {s} (expected gtk, web, or auto)", .{value}),
            .@"--title" => out.title = value,
            .@"--text" => out.text = value,
            .@"--width" => out.width = std.fmt.parseInt(u31, value, 10) catch return fail(arena, bad_int, .{ name, value }),
            .@"--height" => out.height = std.fmt.parseInt(u31, value, 10) catch return fail(arena, bad_int, .{ name, value }),
            .@"--timeout" => out.timeout = std.fmt.parseInt(u32, value, 10) catch return fail(arena, bad_int, .{ name, value }),
            .@"--entry-text" => out.entry_text = value,
            .@"--ok-label" => out.ok_label = value,
            .@"--cancel-label" => out.cancel_label = value,
            .@"--percentage" => {
                const parsed = std.fmt.parseInt(i64, value, 10) catch return fail(arena, bad_int, .{ name, value });
                percentage = @intCast(std.math.clamp(parsed, 0, 100));
            },
            .@"--filename" => out.filename = value,
            .@"--separator" => separator = value,
            .@"--add-entry" => try fields.append(arena, .{ .kind = .entry, .label = value }),
            .@"--add-password" => try fields.append(arena, .{ .kind = .password, .label = value }),
            .@"--add-combo" => try fields.append(arena, .{ .kind = .combo, .label = value }),
            .@"--combo-values" => try combo_value_specs.append(arena, value),
            // The flags, handled above.
            .@"--no-markup", .@"--hide-text", .@"--pulsate", .@"--auto-close", .@"--no-cancel", .@"--directory", .@"--save", .@"--multiple", .@"--confirm-overwrite" => unreachable,
        }
    }

    const m = mode orelse return .{ .err = "missing dialog mode (e.g. --info, --entry, --question, --password, --progress, --file-selection, --forms)" };
    out.mode = m;

    // Validate mode-specific options
    if (out.text != null and m == .file_selection) {
        return fail(arena, "option --text is not supported with {s}", .{m.flagName()});
    }
    const mode_options = [_]struct { used: bool, name: []const u8, mode: Mode }{
        .{ .used = out.entry_text != null, .name = "--entry-text", .mode = .entry },
        .{ .used = out.hide_text, .name = "--hide-text", .mode = .entry },
        .{ .used = out.ok_label != null, .name = "--ok-label", .mode = .question },
        .{ .used = out.cancel_label != null, .name = "--cancel-label", .mode = .question },
        .{ .used = percentage != null, .name = "--percentage", .mode = .progress },
        .{ .used = out.pulsate, .name = "--pulsate", .mode = .progress },
        .{ .used = out.auto_close, .name = "--auto-close", .mode = .progress },
        .{ .used = out.no_cancel, .name = "--no-cancel", .mode = .progress },
        .{ .used = out.directory, .name = "--directory", .mode = .file_selection },
        .{ .used = out.save, .name = "--save", .mode = .file_selection },
        .{ .used = out.multiple, .name = "--multiple", .mode = .file_selection },
        .{ .used = out.filename != null, .name = "--filename", .mode = .file_selection },
        .{ .used = out.confirm_overwrite, .name = "--confirm-overwrite", .mode = .file_selection },
    };
    for (mode_options) |o| {
        if (o.used and m != o.mode) return fail(arena, "option {s} is only supported with {s}", .{ o.name, o.mode.flagName() });
    }
    if (separator != null and m != .file_selection and m != .forms) {
        return .{ .err = "option --separator is only supported with --file-selection and --forms" };
    }
    if ((fields.items.len > 0 or combo_value_specs.items.len > 0) and m != .forms) {
        const opt = if (fields.items.len > 0) "--add-*" else "--combo-values";
        return fail(arena, "option {s} is only supported with --forms", .{opt});
    }

    if (m == .forms) {
        if (fields.items.len == 0) {
            return .{ .err = "--forms requires at least one of --add-entry, --add-password, or --add-combo" };
        }
        var combo_idx: usize = 0;
        for (fields.items) |*field| {
            if (field.kind == .combo and combo_idx < combo_value_specs.items.len) {
                field.combo_values = try splitComboValues(arena, combo_value_specs.items[combo_idx]);
                combo_idx += 1;
            }
        }
        if (combo_idx < combo_value_specs.items.len) {
            return .{ .err = "--combo-values specified more times than --add-combo" };
        }
        out.form_fields = fields.items;
    }

    out.percentage = percentage orelse out.percentage;
    out.separator = separator orelse out.separator;
    return .{ .spec = out };
}

/// Split `--combo-values` (pipe-separated, e.g. `"a|b|c"`).
fn splitComboValues(arena: Allocator, raw: []const u8) ![]const []const u8 {
    if (raw.len == 0) return &.{};
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, raw, '|');
    while (it.next()) |part| try list.append(arena, part);
    return list.items;
}

/// Format field values joined by `separator`, with a trailing newline. One exact allocation,
/// so that no copy of a secret is left behind.
pub fn formatJoined(allocator: Allocator, items: []const []const u8, separator: []const u8) ![]u8 {
    var total: usize = 1; // trailing '\n'
    for (items, 0..) |item, idx| {
        if (idx > 0) total += separator.len;
        total += item.len;
    }
    var out = try allocator.alloc(u8, total);
    var pos: usize = 0;
    for (items, 0..) |item, idx| {
        if (idx > 0) {
            @memcpy(out[pos .. pos + separator.len], separator);
            pos += separator.len;
        }
        @memcpy(out[pos .. pos + item.len], item);
        pos += item.len;
    }
    out[pos] = '\n';
    return out;
}

pub const ProgressUpdate = union(enum) {
    none,
    percent: f64, // clamped to 0.0..100.0
    text: []const u8,
};

/// Parse one line from `--progress` stdin (without trailing `\n`).
pub fn parseProgressLine(raw_line: []const u8) ProgressUpdate {
    const line = std.mem.trimEnd(u8, raw_line, "\r");
    const trimmed = std.mem.trim(u8, line, " \t");
    if (trimmed.len == 0) return .none;
    if (trimmed[0] == '#') {
        const after_hash = std.mem.trimStart(u8, trimmed[1..], " \t");
        return .{ .text = after_hash };
    }
    const parsed = std.fmt.parseFloat(f64, trimmed) catch return .none;
    if (std.math.isNan(parsed)) return .none;
    return .{ .percent = std.math.clamp(parsed, 0.0, 100.0) };
}

pub const usage_text =
    \\Usage: md-dialog [OPTION...]
    \\
    \\Modes (exactly one required):
    \\  --password                       Prompt for a password
    \\  --entry                          Prompt for a text entry
    \\  --question                       Display a question dialog
    \\  --info                           Display an info dialog
    \\  --warning                        Display a warning dialog
    \\  --error                          Display an error dialog
    \\  --progress                       Display a progress dialog reading stdin
    \\  --file-selection                 Display a file chooser dialog
    \\  --forms                          Display a forms dialog
    \\
    \\Common options:
    \\  --title TEXT                     Dialog title
    \\  --text TEXT                      Dialog message text (markup off by default)
    \\  --width N                        Window width
    \\  --height N                       Window height
    \\  --timeout S                      Timeout in seconds (exits 5)
    \\  --no-markup                      Accepted (Pango markup is off by default)
    \\  --frontend MODE                  Accepted and ignored (gtk, web, or auto)
    \\
    \\Mode options:
    \\  --entry-text TEXT                Initial entry text (--entry)
    \\  --hide-text                      Hide entry characters (--entry)
    \\  --ok-label TEXT                  OK/Yes button label (--question)
    \\  --cancel-label TEXT              Cancel/No button label (--question)
    \\  --percentage N                   Initial percentage 0-100 (--progress)
    \\  --pulsate                        Pulsate progress bar (--progress)
    \\  --auto-close                     Close at 100% or EOF (--progress)
    \\  --no-cancel                      Disable Cancel button (--progress)
    \\  --directory                      Select directory (--file-selection)
    \\  --save                           Save mode (--file-selection)
    \\  --multiple                       Allow multiple selection (--file-selection)
    \\  --filename PATH                  Initial path/name (--file-selection)
    \\  --confirm-overwrite              Confirm overwrite (--file-selection)
    \\  --separator STR                  Output separator (default "|")
    \\  --add-entry LABEL                Add text entry field (--forms)
    \\  --add-password LABEL             Add password field (--forms)
    \\  --add-combo LABEL                Add combo box field (--forms)
    \\  --combo-values 'a|b|c'           Values for next --add-combo (--forms)
    \\
    \\Exit codes: 0 = OK, 1 = Cancel/Close, 5 = Timeout, 255 = Error
    \\
;

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

test "parse info with common options and equals syntax" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const args = &[_][]const u8{
        "--info",
        "--title=Notice",
        "--text",
        "Done!",
        "--width",
        "320",
        "--height=120",
        "--timeout",
        "5",
        "--no-markup",
    };
    const res = try parseArgs(arena, args);
    try std.testing.expect(res == .spec);
    const s = res.spec;
    try std.testing.expectEqual(Mode.info, s.mode);
    try std.testing.expectEqualStrings("Notice", s.title.?);
    try std.testing.expectEqualStrings("Done!", s.text.?);
    try std.testing.expectEqual(@as(?i32, 320), s.width);
    try std.testing.expectEqual(@as(?i32, 120), s.height);
    try std.testing.expectEqual(@as(?u32, 5), s.timeout);
}

test "parse all modes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const cases = [_]struct { arg: []const u8, mode: Mode }{
        .{ .arg = "--password", .mode = .password },
        .{ .arg = "--entry", .mode = .entry },
        .{ .arg = "--question", .mode = .question },
        .{ .arg = "--info", .mode = .info },
        .{ .arg = "--warning", .mode = .warning },
        .{ .arg = "--error", .mode = .err },
        .{ .arg = "--progress", .mode = .progress },
        .{ .arg = "--file-selection", .mode = .file_selection },
    };
    for (cases) |c| {
        const args = &[_][]const u8{c.arg};
        const res = try parseArgs(arena, args);
        try std.testing.expect(res == .spec);
        try std.testing.expectEqual(c.mode, res.spec.mode);
    }
}

test "parse password sensitivity" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const pw = (try parseArgs(arena, &.{ "--password", "--text", "Enter pw" })).spec;
    try std.testing.expect(pw.hasSensitiveOutput());

    const entry_plain = (try parseArgs(arena, &.{ "--entry", "--entry-text", "hi" })).spec;
    try std.testing.expect(!entry_plain.hasSensitiveOutput());

    const entry_hidden = (try parseArgs(arena, &.{ "--entry", "--hide-text" })).spec;
    try std.testing.expect(entry_hidden.hasSensitiveOutput());
}

test "parse entry options" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const res = try parseArgs(arena, &.{ "--title", "Name", "--entry", "--text", "Your name?", "--entry-text", "Alice", "--hide-text" });
    const s = res.spec;
    try std.testing.expectEqual(Mode.entry, s.mode);
    try std.testing.expectEqualStrings("Name", s.title.?);
    try std.testing.expectEqualStrings("Your name?", s.text.?);
    try std.testing.expectEqualStrings("Alice", s.entry_text.?);
    try std.testing.expect(s.hide_text);
}

test "parse question options" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s = (try parseArgs(arena, &.{ "--question", "--text", "Sure?", "--ok-label", "Yep", "--cancel-label", "Nope" })).spec;
    try std.testing.expectEqual(Mode.question, s.mode);
    try std.testing.expectEqualStrings("Sure?", s.text.?);
    try std.testing.expectEqualStrings("Yep", s.ok_label.?);
    try std.testing.expectEqualStrings("Nope", s.cancel_label.?);
}

test "parse progress options and clamping" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s = (try parseArgs(arena, &.{ "--progress", "--text", "Working", "--percentage", "150", "--pulsate", "--auto-close", "--no-cancel" })).spec;
    try std.testing.expectEqual(Mode.progress, s.mode);
    try std.testing.expectEqual(@as(u8, 100), s.percentage);
    try std.testing.expect(s.pulsate);
    try std.testing.expect(s.auto_close);
    try std.testing.expect(s.no_cancel);

    const s2 = (try parseArgs(arena, &.{ "--progress", "--percentage", "-10" })).spec;
    try std.testing.expectEqual(@as(u8, 0), s2.percentage);
}

test "parse file-selection options" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s = (try parseArgs(arena, &.{
        "--file-selection",
        "--directory",
        "--save",
        "--multiple",
        "--separator",
        ",",
        "--filename",
        "/tmp/out.zip",
        "--confirm-overwrite",
    })).spec;
    try std.testing.expectEqual(Mode.file_selection, s.mode);
    try std.testing.expect(s.directory);
    try std.testing.expect(s.save);
    try std.testing.expect(s.multiple);
    try std.testing.expect(s.confirm_overwrite);
    try std.testing.expectEqualStrings(",", s.separator);
    try std.testing.expectEqualStrings("/tmp/out.zip", s.filename.?);
}

test "parse forms preserves field order and pairs combo values" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s = (try parseArgs(arena, &.{
        "--forms",
        "--text",
        "Create archive",
        "--add-entry",
        "Name",
        "--add-combo",
        "Format",
        "--combo-values",
        "zip|tar.gz|7z",
        "--add-password",
        "Passphrase",
        "--add-combo",
        "Level",
        "--combo-values",
        "fast|best",
        "--separator",
        "::",
    })).spec;
    try std.testing.expectEqual(Mode.forms, s.mode);
    try std.testing.expectEqualStrings("::", s.separator);
    try std.testing.expect(s.hasSensitiveOutput());
    try std.testing.expectEqual(@as(usize, 4), s.form_fields.len);

    try std.testing.expectEqual(FormFieldKind.entry, s.form_fields[0].kind);
    try std.testing.expectEqualStrings("Name", s.form_fields[0].label);

    try std.testing.expectEqual(FormFieldKind.combo, s.form_fields[1].kind);
    try std.testing.expectEqualStrings("Format", s.form_fields[1].label);
    try std.testing.expectEqual(@as(usize, 3), s.form_fields[1].combo_values.len);
    try std.testing.expectEqualStrings("zip", s.form_fields[1].combo_values[0]);
    try std.testing.expectEqualStrings("tar.gz", s.form_fields[1].combo_values[1]);
    try std.testing.expectEqualStrings("7z", s.form_fields[1].combo_values[2]);

    try std.testing.expectEqual(FormFieldKind.password, s.form_fields[2].kind);
    try std.testing.expectEqualStrings("Passphrase", s.form_fields[2].label);

    try std.testing.expectEqual(FormFieldKind.combo, s.form_fields[3].kind);
    try std.testing.expectEqualStrings("Level", s.form_fields[3].label);
    try std.testing.expectEqual(@as(usize, 2), s.form_fields[3].combo_values.len);
    try std.testing.expectEqualStrings("best", s.form_fields[3].combo_values[1]);
}

test "unknown option error names the option" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const r1 = try parseArgs(arena, &.{ "--info", "--calendar" });
    try std.testing.expect(r1 == .err);
    try std.testing.expect(std.mem.indexOf(u8, r1.err, "--calendar") != null);

    const r2 = try parseArgs(arena, &.{ "--list=foo", "--info" });
    try std.testing.expect(r2 == .err);
    try std.testing.expect(std.mem.indexOf(u8, r2.err, "--list") != null);

    const r3 = try parseArgs(arena, &.{"-z"});
    try std.testing.expect(r3 == .err);
    try std.testing.expect(std.mem.indexOf(u8, r3.err, "-z") != null);
}

test "conflicting modes and mismatched options error loudly" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--error" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--title", "no mode" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--hide-text" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--separator", "," })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--entry", "--ok-label", "Go" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--file-selection", "--text", "bad" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{"--forms"})) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--forms", "--add-entry", "a", "--combo-values", "x|y" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--width", "abc" })) == .err);
    try std.testing.expect((try parseArgs(arena, &.{ "--info", "--timeout", "-2" })) == .err);
}

test "formatJoined" {
    const alloc = std.testing.allocator;

    const line = try formatJoined(alloc, &.{"secret"}, "|");
    defer alloc.free(line);
    try std.testing.expectEqualStrings("secret\n", line);

    const def_sep = try formatJoined(alloc, &.{ "alice", "zip", "hunter2" }, "|");
    defer alloc.free(def_sep);
    try std.testing.expectEqualStrings("alice|zip|hunter2\n", def_sep);

    const custom_sep = try formatJoined(alloc, &.{ "/a/b", "/c/d" }, "\n");
    defer alloc.free(custom_sep);
    try std.testing.expectEqualStrings("/a/b\n/c/d\n", custom_sep);

    const empty_mid = try formatJoined(alloc, &.{ "one", "", "three" }, "::");
    defer alloc.free(empty_mid);
    try std.testing.expectEqualStrings("one::::three\n", empty_mid);
}

test "parseProgressLine" {
    switch (parseProgressLine("42")) {
        .percent => |p| try std.testing.expectEqual(@as(f64, 42.0), p),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("  75.5\r")) {
        .percent => |p| try std.testing.expectEqual(@as(f64, 75.5), p),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("120")) {
        .percent => |p| try std.testing.expectEqual(@as(f64, 100.0), p),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("-5")) {
        .percent => |p| try std.testing.expectEqual(@as(f64, 0.0), p),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("# Extracting files...\r")) {
        .text => |t| try std.testing.expectEqualStrings("Extracting files...", t),
        else => return error.TestUnexpectedResult,
    }
    switch (parseProgressLine("#")) {
        .text => |t| try std.testing.expectEqualStrings("", t),
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expect(parseProgressLine("   ") == .none);
    try std.testing.expect(parseProgressLine("garbage") == .none);
}

test "--frontend is accepted and ignored" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expect((try parseArgs(arena, &.{ "--frontend", "gtk", "--info" })) == .spec);
    try std.testing.expect((try parseArgs(arena, &.{ "--frontend=web", "--info" })) == .spec);

    const bad = try parseArgs(arena, &.{ "--frontend", "motif", "--info" });
    try std.testing.expect(std.mem.indexOf(u8, bad.err, "--frontend") != null);
}
