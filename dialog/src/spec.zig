const std = @import("std");
const Allocator = std.mem.Allocator;

pub const FrontendChoice = enum {
    auto,
    gtk,
    web,
};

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

    pub fn defaultTitle(self: Mode) [:0]const u8 {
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
    label: [:0]const u8,
    combo_values: []const [:0]const u8 = &.{},
};

pub const DialogSpec = struct {
    mode: Mode,
    frontend: FrontendChoice = .auto,

    // Common options
    title: ?[:0]const u8 = null,
    text: ?[:0]const u8 = null,
    width: ?i32 = null,
    height: ?i32 = null,
    timeout: ?u32 = null,
    no_markup: bool = true, // markup is always off by default; flag accepted

    // --entry
    entry_text: ?[:0]const u8 = null,
    hide_text: bool = false,

    // --question
    ok_label: ?[:0]const u8 = null,
    cancel_label: ?[:0]const u8 = null,

    // --progress
    percentage: u8 = 0,
    pulsate: bool = false,
    auto_close: bool = false,
    no_cancel: bool = false,

    // --file-selection
    directory: bool = false,
    save: bool = false,
    multiple: bool = false,
    filename: ?[:0]const u8 = null,
    confirm_overwrite: bool = false,

    // --file-selection / --forms
    separator: [:0]const u8 = "|",

    // --forms
    form_fields: []const FormField = &.{},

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

pub const Result = struct {
    exit_code: ExitCode,
    /// Optional stdout payload (already formatted, including trailing newline if desired).
    output: ?[]u8 = null,
    /// Optional stderr message (used when exit_code == .err).
    error_message: ?[]const u8 = null,
    /// If true, `output` contains sensitive data (e.g., password) and must be zeroed after writing.
    sensitive: bool = false,
    /// True if `output` was allocated via the caller's allocator and should be freed.
    output_allocated: bool = false,

    pub fn deinit(self: *Result, allocator: Allocator) void {
        if (self.output) |buf| {
            if (self.sensitive) {
                std.crypto.secureZero(u8, buf);
            }
            if (self.output_allocated) {
                allocator.free(buf);
            }
            self.output = null;
        }
    }
};

pub const ParseResult = union(enum) {
    spec: DialogSpec,
    help,
    err: []const u8,
};

const PendingField = struct {
    kind: FormFieldKind,
    label: [:0]const u8,
};

pub fn parseArgs(arena: Allocator, args: []const [:0]const u8) !ParseResult {
    var mode: ?Mode = null;
    var frontend_choice: FrontendChoice = .auto;

    var title: ?[:0]const u8 = null;
    var text: ?[:0]const u8 = null;
    var width: ?i32 = null;
    var height: ?i32 = null;
    var timeout: ?u32 = null;
    var no_markup: bool = true;

    var entry_text: ?[:0]const u8 = null;
    var hide_text: bool = false;
    var used_entry_text = false;
    var used_hide_text = false;

    var ok_label: ?[:0]const u8 = null;
    var cancel_label: ?[:0]const u8 = null;
    var used_ok_label = false;
    var used_cancel_label = false;

    var percentage: u8 = 0;
    var pulsate = false;
    var auto_close = false;
    var no_cancel = false;
    var used_percentage = false;

    var directory = false;
    var save = false;
    var multiple = false;
    var filename: ?[:0]const u8 = null;
    var confirm_overwrite = false;
    var used_filename = false;

    var separator: [:0]const u8 = "|";
    var used_separator = false;

    var used_text = false;

    var pending_fields: std.ArrayList(PendingField) = .empty;
    var combo_value_specs: std.ArrayList([:0]const u8) = .empty;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg: []const u8 = args[i];

        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            return .help;
        }

        // Split `--name=value` if present.
        var name = arg;
        var inline_val: ?[]const u8 = null;
        if (std.mem.startsWith(u8, arg, "--")) {
            if (std.mem.indexOfScalar(u8, arg, '=')) |eq| {
                name = arg[0..eq];
                inline_val = arg[eq + 1 ..];
            }
        } else {
            return .{ .err = try std.fmt.allocPrint(arena, "unknown option: {s}", .{arg}) };
        }

        // Mode flags (take no value)
        if (parseMode(name)) |m| {
            if (inline_val != null) {
                return .{ .err = try std.fmt.allocPrint(arena, "option {s} does not take a value", .{name}) };
            }
            if (mode) |existing| {
                return .{ .err = try std.fmt.allocPrint(arena, "conflicting dialog modes: {s} and {s}", .{ existing.flagName(), name }) };
            }
            mode = m;
            continue;
        }

        // Boolean flags (take no value)
        if (std.mem.eql(u8, name, "--no-markup")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            no_markup = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--hide-text")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            hide_text = true;
            used_hide_text = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--pulsate")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            pulsate = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--auto-close")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            auto_close = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--no-cancel")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            no_cancel = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--directory")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            directory = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--save")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            save = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--multiple")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            multiple = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--confirm-overwrite")) {
            if (inline_val != null) return .{ .err = try noValueErr(arena, name) };
            confirm_overwrite = true;
            continue;
        }

        // Value-taking options
        if (std.mem.eql(u8, name, "--frontend")) {
            const raw = takeValue(args, &i, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            frontend_choice = parseFrontendChoice(raw) orelse
                return .{ .err = try std.fmt.allocPrint(arena, "invalid value for --frontend: {s} (expected gtk, web, or auto)", .{raw}) };
            continue;
        }
        if (std.mem.eql(u8, name, "--title")) {
            title = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            continue;
        }
        if (std.mem.eql(u8, name, "--text")) {
            text = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            used_text = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--width")) {
            const raw = takeValue(args, &i, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            width = parseNonNegativeInt(i32, raw) orelse return .{ .err = try invalidIntErr(arena, name, raw) };
            continue;
        }
        if (std.mem.eql(u8, name, "--height")) {
            const raw = takeValue(args, &i, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            height = parseNonNegativeInt(i32, raw) orelse return .{ .err = try invalidIntErr(arena, name, raw) };
            continue;
        }
        if (std.mem.eql(u8, name, "--timeout")) {
            const raw = takeValue(args, &i, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            timeout = parseNonNegativeInt(u32, raw) orelse return .{ .err = try invalidIntErr(arena, name, raw) };
            continue;
        }
        if (std.mem.eql(u8, name, "--entry-text")) {
            entry_text = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            used_entry_text = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--ok-label")) {
            ok_label = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            used_ok_label = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--cancel-label")) {
            cancel_label = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            used_cancel_label = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--percentage")) {
            const raw = takeValue(args, &i, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            const parsed = std.fmt.parseInt(i64, raw, 10) catch return .{ .err = try invalidIntErr(arena, name, raw) };
            percentage = @intCast(std.math.clamp(parsed, 0, 100));
            used_percentage = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--filename")) {
            filename = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            used_filename = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--separator")) {
            separator = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            used_separator = true;
            continue;
        }
        if (std.mem.eql(u8, name, "--add-entry")) {
            const label = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            try pending_fields.append(arena, .{ .kind = .entry, .label = label });
            continue;
        }
        if (std.mem.eql(u8, name, "--add-password")) {
            const label = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            try pending_fields.append(arena, .{ .kind = .password, .label = label });
            continue;
        }
        if (std.mem.eql(u8, name, "--add-combo")) {
            const label = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            try pending_fields.append(arena, .{ .kind = .combo, .label = label });
            continue;
        }
        if (std.mem.eql(u8, name, "--combo-values")) {
            const raw = try takeValueZ(arena, args, &i, name, inline_val) orelse return .{ .err = try missingValueErr(arena, name) };
            try combo_value_specs.append(arena, raw);
            continue;
        }

        return .{ .err = try std.fmt.allocPrint(arena, "unknown option: {s}", .{name}) };
    }

    const m = mode orelse return .{ .err = "missing dialog mode (e.g. --info, --entry, --question, --password, --progress, --file-selection, --forms)" };

    // Validate mode-specific options
    if (used_text and m == .file_selection) {
        return .{ .err = try std.fmt.allocPrint(arena, "option --text is not supported with {s}", .{m.flagName()}) };
    }
    if ((used_entry_text or used_hide_text) and m != .entry) {
        const opt = if (used_entry_text) "--entry-text" else "--hide-text";
        return .{ .err = try std.fmt.allocPrint(arena, "option {s} is only supported with --entry", .{opt}) };
    }
    if ((used_ok_label or used_cancel_label) and m != .question) {
        const opt = if (used_ok_label) "--ok-label" else "--cancel-label";
        return .{ .err = try std.fmt.allocPrint(arena, "option {s} is only supported with --question", .{opt}) };
    }
    if ((used_percentage or pulsate or auto_close or no_cancel) and m != .progress) {
        const opt = if (used_percentage)
            "--percentage"
        else if (pulsate)
            "--pulsate"
        else if (auto_close)
            "--auto-close"
        else
            "--no-cancel";
        return .{ .err = try std.fmt.allocPrint(arena, "option {s} is only supported with --progress", .{opt}) };
    }
    if ((directory or save or multiple or used_filename or confirm_overwrite) and m != .file_selection) {
        const opt = if (directory)
            "--directory"
        else if (save)
            "--save"
        else if (multiple)
            "--multiple"
        else if (used_filename)
            "--filename"
        else
            "--confirm-overwrite";
        return .{ .err = try std.fmt.allocPrint(arena, "option {s} is only supported with --file-selection", .{opt}) };
    }
    if (used_separator and m != .file_selection and m != .forms) {
        return .{ .err = try std.fmt.allocPrint(arena, "option --separator is only supported with --file-selection and --forms", .{}) };
    }
    if ((pending_fields.items.len > 0 or combo_value_specs.items.len > 0) and m != .forms) {
        const opt = if (pending_fields.items.len > 0) "--add-*" else "--combo-values";
        return .{ .err = try std.fmt.allocPrint(arena, "option {s} is only supported with --forms", .{opt}) };
    }

    var form_fields: []const FormField = &.{};
    if (m == .forms) {
        if (pending_fields.items.len == 0) {
            return .{ .err = "--forms requires at least one of --add-entry, --add-password, or --add-combo" };
        }
        var fields = try arena.alloc(FormField, pending_fields.items.len);
        var combo_idx: usize = 0;
        for (pending_fields.items, 0..) |pf, idx| {
            var values: []const [:0]const u8 = &.{};
            if (pf.kind == .combo and combo_idx < combo_value_specs.items.len) {
                values = try splitComboValues(arena, combo_value_specs.items[combo_idx]);
                combo_idx += 1;
            }
            fields[idx] = .{
                .kind = pf.kind,
                .label = pf.label,
                .combo_values = values,
            };
        }
        if (combo_idx < combo_value_specs.items.len) {
            return .{ .err = "--combo-values specified more times than --add-combo" };
        }
        form_fields = fields;
    }

    return .{
        .spec = .{
            .mode = m,
            .frontend = frontend_choice,
            .title = title,
            .text = text,
            .width = width,
            .height = height,
            .timeout = timeout,
            .no_markup = no_markup,
            .entry_text = entry_text,
            .hide_text = hide_text,
            .ok_label = ok_label,
            .cancel_label = cancel_label,
            .percentage = percentage,
            .pulsate = pulsate,
            .auto_close = auto_close,
            .no_cancel = no_cancel,
            .directory = directory,
            .save = save,
            .multiple = multiple,
            .filename = filename,
            .confirm_overwrite = confirm_overwrite,
            .separator = separator,
            .form_fields = form_fields,
        },
    };
}

pub fn parseFrontendChoice(raw: []const u8) ?FrontendChoice {
    if (std.mem.eql(u8, raw, "auto")) return .auto;
    if (std.mem.eql(u8, raw, "gtk")) return .gtk;
    if (std.mem.eql(u8, raw, "web")) return .web;
    return null;
}

fn parseMode(name: []const u8) ?Mode {
    if (std.mem.eql(u8, name, "--password")) return .password;
    if (std.mem.eql(u8, name, "--entry")) return .entry;
    if (std.mem.eql(u8, name, "--question")) return .question;
    if (std.mem.eql(u8, name, "--info")) return .info;
    if (std.mem.eql(u8, name, "--warning")) return .warning;
    if (std.mem.eql(u8, name, "--error")) return .err;
    if (std.mem.eql(u8, name, "--progress")) return .progress;
    if (std.mem.eql(u8, name, "--file-selection")) return .file_selection;
    if (std.mem.eql(u8, name, "--forms")) return .forms;
    return null;
}

fn takeValue(args: []const [:0]const u8, i: *usize, inline_val: ?[]const u8) ?[]const u8 {
    if (inline_val) |v| return v;
    if (i.* + 1 >= args.len) return null;
    i.* += 1;
    return args[i.*];
}

fn takeValueZ(arena: Allocator, args: []const [:0]const u8, i: *usize, name: []const u8, inline_val: ?[]const u8) !?[:0]const u8 {
    _ = name;
    if (inline_val) |v| {
        return try arena.dupeSentinel(u8, v, 0);
    }
    if (i.* + 1 >= args.len) return null;
    i.* += 1;
    return args[i.*];
}

fn missingValueErr(arena: Allocator, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "option {s} requires a value", .{name});
}

fn noValueErr(arena: Allocator, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "option {s} does not take a value", .{name});
}

fn invalidIntErr(arena: Allocator, name: []const u8, raw: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "invalid integer for {s}: {s}", .{ name, raw });
}

fn parseNonNegativeInt(comptime T: type, raw: []const u8) ?T {
    const val = std.fmt.parseInt(T, raw, 10) catch return null;
    if (val < 0) return null;
    return val;
}

/// Split `--combo-values` (pipe-separated, e.g. `"a|b|c"`) into NUL-terminated slices.
pub fn splitComboValues(arena: Allocator, raw: []const u8) ![]const [:0]const u8 {
    if (raw.len == 0) return &.{};
    var list: std.ArrayList([:0]const u8) = .empty;
    var it = std.mem.splitScalar(u8, raw, '|');
    while (it.next()) |part| {
        try list.append(arena, try arena.dupeSentinel(u8, part, 0));
    }
    return list.toOwnedSlice(arena);
}

/// Format a single stdout line (`value + "\n"`).
pub fn formatLine(allocator: Allocator, value: []const u8) ![]u8 {
    var out = try allocator.alloc(u8, value.len + 1);
    @memcpy(out[0..value.len], value);
    out[value.len] = '\n';
    return out;
}

/// Format multiple field values joined by `separator`, with a trailing newline.
/// Used for both `--forms` and `--file-selection --multiple`.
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

pub const FilenameParts = struct {
    dir: ?[]const u8,
    base: ?[]const u8,
};

/// Split a `--filename` path into optional directory and basename parts.
pub fn splitFilename(path: []const u8) FilenameParts {
    if (path.len == 0) return .{ .dir = null, .base = null };
    if (path[path.len - 1] == '/') return .{ .dir = path, .base = null };
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| {
        const dir = if (slash == 0) "/" else path[0..slash];
        const base = path[slash + 1 ..];
        return .{ .dir = dir, .base = if (base.len > 0) base else null };
    }
    return .{ .dir = null, .base = path };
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
    \\  --frontend MODE                  Frontend: gtk, web, or auto (default auto)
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

    const args = &[_][:0]const u8{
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
    try std.testing.expect(s.no_markup);
}

test "parse all modes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const cases = [_]struct { arg: [:0]const u8, mode: Mode }{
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
        const args = &[_][:0]const u8{c.arg};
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

test "formatJoined and formatLine" {
    const alloc = std.testing.allocator;

    const line = try formatLine(alloc, "secret");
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

test "splitFilename" {
    const p1 = splitFilename("/home/david/archive.tar.gz");
    try std.testing.expectEqualStrings("/home/david", p1.dir.?);
    try std.testing.expectEqualStrings("archive.tar.gz", p1.base.?);

    const p2 = splitFilename("/tmp/");
    try std.testing.expectEqualStrings("/tmp/", p2.dir.?);
    try std.testing.expect(p2.base == null);

    const p3 = splitFilename("file.txt");
    try std.testing.expect(p3.dir == null);
    try std.testing.expectEqualStrings("file.txt", p3.base.?);

    const p4 = splitFilename("/rootfile");
    try std.testing.expectEqualStrings("/", p4.dir.?);
    try std.testing.expectEqualStrings("rootfile", p4.base.?);
}

test "parse --frontend option" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const s_auto = (try parseArgs(arena, &.{"--info"})).spec;
    try std.testing.expectEqual(FrontendChoice.auto, s_auto.frontend);

    const s_gtk = (try parseArgs(arena, &.{ "--frontend", "gtk", "--info" })).spec;
    try std.testing.expectEqual(FrontendChoice.gtk, s_gtk.frontend);

    const s_web = (try parseArgs(arena, &.{ "--frontend=web", "--info" })).spec;
    try std.testing.expectEqual(FrontendChoice.web, s_web.frontend);

    const s_bad = try parseArgs(arena, &.{ "--frontend", "motif", "--info" });
    try std.testing.expect(s_bad == .err);
    try std.testing.expect(std.mem.indexOf(u8, s_bad.err, "--frontend") != null);
}
