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
    area_selection,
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
            .area_selection => "--area-selection",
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
            .area_selection => "Select an area",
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

/// A line like `{"step":"bar","label":"md-bar","state":"running"}` in `--progress` input: adds a
/// step to the list under the bar, or replaces the one with the same `step`.
pub const Step = struct {
    step: []const u8,
    label: []const u8,
    state: enum { waiting, running, done, warning, failed } = .waiting,
    /// What it is doing, or how it went.
    detail: ?[]const u8 = null,
    seconds: ?u32 = null,
    /// Shown below the step, like the end of a failed command's output.
    log: ?[]const u8 = null,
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

    // --file-selection, and `filename` also for the picture of --area-selection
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
    @"--title",
    @"--text",
    @"--width",
    @"--height",
    @"--timeout",
    @"--frontend",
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
            // Legacy callers can still request a frontend. All modes use Aerogel.
            .@"--frontend" => if (std.meta.stringToEnum(enum { gtk, web, auto }, value) == null)
                return fail(arena, "unknown frontend: {s}", .{value}),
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

    const m = mode orelse return .{ .err = "missing dialog mode (e.g. --info, --entry, --question, --password, --progress, --file-selection, --area-selection, --forms)" };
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
        .{ .used = out.filename != null and m != .area_selection, .name = "--filename", .mode = .file_selection },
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

    if (m == .area_selection and out.filename == null) return .{ .err = "--area-selection requires --filename" };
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
    /// From a `| text` line: a line of terminal output.
    output: []const u8,
    none,
    percent: f64, // clamped to 0.0..100.0
    text: []const u8,
};

/// Parse one line from `--progress` stdin (without trailing `\n`).
pub fn parseProgressLine(raw_line: []const u8) ProgressUpdate {
    const line = std.mem.trimEnd(u8, raw_line, "\r");
    const trimmed = std.mem.trim(u8, line, " \t");
    if (trimmed.len == 0) return .none;
    if (line[0] == '|') return .{ .output = if (std.mem.startsWith(u8, line, "| ")) line[2..] else line[1..] };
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
    \\  --area-selection                 Select a part of a full-screen picture (--filename)
    \\  --forms                          Display a forms dialog
    \\
    \\Common options:
    \\  --title TEXT                     Dialog title
    \\  --text TEXT                      Dialog message text (markup off by default)
    \\  --width N                        Window width
    \\  --height N                       Window height
    \\  --timeout S                      Timeout in seconds (exits 5)
    \\  --no-markup                      Accepted (Pango markup is off by default)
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
