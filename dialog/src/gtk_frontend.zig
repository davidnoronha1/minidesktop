const std = @import("std");
const Allocator = std.mem.Allocator;
const spec = @import("spec.zig");
const frontend = @import("frontend.zig");
const gtk_mod = @import("gtk.zig");
const GtkWidget = gtk_mod.GtkWidget;
const gboolean = gtk_mod.gboolean;

pub const app_id: [:0]const u8 = "md-dialog";

/// Build the `Frontend` interface backed by runtime-loaded GTK3.
pub fn asFrontend() frontend.Frontend {
    return .{
        .name = "gtk",
        .ctx = null,
        .openFn = open,
    };
}

/// Fast probe used by `--frontend auto`: returns true if `libgtk-3.so.0` is
/// loadable and a Wayland or X11 display env var is present.
pub fn isAvailable(environ_map: *const std.process.Environ.Map) bool {
    const has_wayland = if (environ_map.get("WAYLAND_DISPLAY")) |v| v.len > 0 else false;
    const has_x11 = if (environ_map.get("DISPLAY")) |v| v.len > 0 else false;
    if (!has_wayland and !has_x11) return false;
    const handle = std.c.dlopen("libgtk-3.so.0", .{ .LAZY = true }) orelse return false;
    _ = handle;
    return true;
}

const QueuedEvent = union(enum) {
    percent: f64,
    text: [:0]u8,
    eof: bool,
    finish,
    timeout,
    close,
};

const GtkSession = struct {
    allocator: Allocator,
    lib: gtk_mod.Lib,
    spec_ref: *const spec.DialogSpec,
    dialog: *GtkWidget,

    // Mode-specific widgets
    entry: ?*GtkWidget = null,
    progress_label: ?*GtkWidget = null,
    progress_bar: ?*GtkWidget = null,
    form_widgets: []*GtkWidget = &.{},

    // Thread-safe event queue fed by `post()` and drained on GTK's main loop.
    lock: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    events: std.ArrayList(QueuedEvent) = .empty,
    idle_source_id: c_uint = 0,
    resize_idle_id: c_uint = 0,
    pulsate_source_id: c_uint = 0,
    in_run: bool = false,
    finished: bool = false,
    closed: bool = false,
    pending_kind: ?frontend.RawResult.Kind = null,
    forced_kind: ?frontend.RawResult.Kind = null,

    // Optional startup tracing (MD_DIALOG_TRACE_STARTUP=1).
    start_us: i64 = 0,
    trace_startup: bool = false,
    mapped_logged: bool = false,
    resized_once: bool = false,

    fn spinLock(self: *GtkSession) void {
        while (self.lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    fn spinUnlock(self: *GtkSession) void {
        self.lock.store(false, .release);
    }
};

fn onResizeIdle(user_data: ?*anyopaque) callconv(.c) gboolean {
    const s: *GtkSession = @ptrCast(@alignCast(user_data.?));
    s.resize_idle_id = 0;
    if (s.closed or s.finished) return gtk_mod.G_SOURCE_REMOVE;
    const w: i32 = s.spec_ref.width orelse 760;
    const h: i32 = s.spec_ref.height orelse 520;
    s.lib.gtk.gtk_window_resize(s.dialog, w, h);
    return gtk_mod.G_SOURCE_REMOVE;
}

fn onMap(widget: *GtkWidget, user_data: ?*anyopaque) callconv(.c) void {
    _ = widget;
    const s: *GtkSession = @ptrCast(@alignCast(user_data.?));
    if (s.spec_ref.mode == .file_selection and !s.resized_once) {
        s.resized_once = true;
        s.resize_idle_id = s.lib.glib.g_idle_add(onResizeIdle, s);
    }
    if (s.trace_startup and !s.mapped_logged) {
        s.mapped_logged = true;
        traceMs("window_mapped", s.lib.glib.g_get_monotonic_time() - s.start_us);
    }
}

fn traceMs(label: []const u8, elapsed_us: i64) void {
    var buf: [128]u8 = undefined;
    const whole = @divTrunc(elapsed_us, 1000);
    const frac = @mod(@abs(elapsed_us), 1000);
    const msg = std.fmt.bufPrint(&buf, "md-dialog trace: {s}={d}.{d:0>3}ms\n", .{ label, whole, frac }) catch return;
    _ = std.c.write(2, msg.ptr, msg.len);
}

fn shouldTraceStartup() bool {
    const val = std.c.getenv("MD_DIALOG_TRACE_STARTUP") orelse return false;
    const s = std.mem.span(val);
    return s.len > 0 and !std.mem.eql(u8, s, "0");
}

fn onPulsate(user_data: ?*anyopaque) callconv(.c) gboolean {
    const s: *GtkSession = @ptrCast(@alignCast(user_data.?));
    if (s.finished or s.closed) {
        s.pulsate_source_id = 0;
        return gtk_mod.G_SOURCE_REMOVE;
    }
    if (s.progress_bar) |bar| {
        s.lib.gtk.gtk_progress_bar_pulse(bar);
    }
    return gtk_mod.G_SOURCE_CONTINUE;
}

fn stopPulsate(s: *GtkSession) void {
    if (s.pulsate_source_id != 0) {
        _ = s.lib.glib.g_source_remove(s.pulsate_source_id);
        s.pulsate_source_id = 0;
    }
}

fn applyForcedEnd(s: *GtkSession, kind: frontend.RawResult.Kind) void {
    if (s.finished or s.closed) return;
    s.finished = true;
    s.forced_kind = kind;
    stopPulsate(s);
    if (s.in_run) {
        const resp: c_int = if (kind == .ok) gtk_mod.GTK_RESPONSE_OK else gtk_mod.GTK_RESPONSE_NONE;
        s.lib.gtk.gtk_dialog_response(s.dialog, resp);
    } else {
        s.pending_kind = kind;
    }
}

fn drainEvents(user_data: ?*anyopaque) callconv(.c) gboolean {
    const s: *GtkSession = @ptrCast(@alignCast(user_data.?));

    var local: std.ArrayList(QueuedEvent) = .empty;
    defer {
        for (local.items) |ev| {
            if (ev == .text) std.heap.c_allocator.free(ev.text);
        }
        local.deinit(std.heap.c_allocator);
    }

    s.spinLock();
    s.idle_source_id = 0;
    local = s.events;
    s.events = .empty;
    s.spinUnlock();

    if (s.closed) return gtk_mod.G_SOURCE_REMOVE;

    for (local.items) |ev| {
        switch (ev) {
            .percent => |pct| {
                if (s.progress_bar) |bar| {
                    s.lib.gtk.gtk_progress_bar_set_fraction(bar, pct / 100.0);
                }
            },
            .text => |txt| {
                if (s.progress_label) |lbl| {
                    s.lib.gtk.gtk_label_set_text(lbl, txt.ptr);
                }
            },
            .eof => |auto_close| {
                stopPulsate(s);
                if (!auto_close) {
                    if (s.progress_bar) |bar| {
                        s.lib.gtk.gtk_progress_bar_set_fraction(bar, 1.0);
                    }
                    s.lib.gtk.gtk_dialog_set_response_sensitive(s.dialog, gtk_mod.GTK_RESPONSE_OK, 1);
                }
            },
            .finish => applyForcedEnd(s, .ok),
            .timeout => applyForcedEnd(s, .timed_out),
            .close => applyForcedEnd(s, .cancel),
        }
    }

    return gtk_mod.G_SOURCE_REMOVE;
}

fn postFn(ctx: *anyopaque, event: frontend.Event) void {
    const s: *GtkSession = @ptrCast(@alignCast(ctx));
    const qev: QueuedEvent = switch (event) {
        .progress_percent => |p| .{ .percent = p },
        .progress_text => |t| blk: {
            const z = std.heap.c_allocator.dupeSentinel(u8, t, 0) catch return;
            break :blk .{ .text = z };
        },
        .progress_eof => |e| .{ .eof = e.auto_close },
        .finish => .finish,
        .timeout => .timeout,
        .close => .close,
    };

    s.spinLock();
    if (s.closed) {
        s.spinUnlock();
        if (qev == .text) std.heap.c_allocator.free(qev.text);
        return;
    }
    s.events.append(std.heap.c_allocator, qev) catch {
        s.spinUnlock();
        if (qev == .text) std.heap.c_allocator.free(qev.text);
        return;
    };
    const need_idle = s.idle_source_id == 0;
    if (need_idle) {
        s.idle_source_id = s.lib.glib.g_idle_add(drainEvents, s);
    }
    s.spinUnlock();
}

fn waitFn(ctx: *anyopaque) frontend.RawResult {
    const s: *GtkSession = @ptrCast(@alignCast(ctx));

    // Process any events posted before `wait()` entered the main loop.
    _ = drainEvents(s);
    if (s.pending_kind) |k| {
        return .{ .kind = k };
    }

    if (s.trace_startup or s.spec_ref.mode == .file_selection) {
        _ = s.lib.gobject.g_signal_connect_data(@ptrCast(s.dialog), "map", @ptrCast(&onMap), s, null, 1); // G_CONNECT_AFTER
    }
    if (s.spec_ref.mode == .progress and s.spec_ref.pulsate and !s.finished) {
        s.pulsate_source_id = s.lib.glib.g_timeout_add(100, onPulsate, s);
    }

    s.lib.gtk.gtk_widget_show_all(s.dialog);
    if (s.entry) |e| {
        s.lib.gtk.gtk_widget_grab_focus(e);
    } else if (s.form_widgets.len > 0) {
        s.lib.gtk.gtk_widget_grab_focus(s.form_widgets[0]);
    }

    s.in_run = true;
    const resp = s.lib.gtk.gtk_dialog_run(s.dialog);
    s.in_run = false;
    s.finished = true;
    stopPulsate(s);

    if (s.forced_kind) |k| {
        return .{ .kind = k };
    }

    return collectResult(s, resp);
}

fn collectResult(s: *GtkSession, resp: c_int) frontend.RawResult {
    const sp = s.spec_ref;
    switch (sp.mode) {
        .info, .warning, .err, .question, .progress => {
            return .{ .kind = if (resp == gtk_mod.GTK_RESPONSE_OK) .ok else .cancel };
        },
        .password, .entry => {
            if (resp != gtk_mod.GTK_RESPONSE_OK) return .{ .kind = .cancel };
            const entry = s.entry orelse return .{ .kind = .cancel };
            const raw = std.mem.span(s.lib.gtk.gtk_entry_get_text(entry));
            const vals = s.allocator.alloc([]u8, 1) catch return .{ .kind = .err, .error_message = "out of memory" };
            vals[0] = s.allocator.dupe(u8, raw) catch {
                s.allocator.free(vals);
                return .{ .kind = .err, .error_message = "out of memory" };
            };
            if (sp.mode == .password or sp.hide_text) {
                s.lib.gtk.gtk_entry_set_text(entry, "");
            }
            return .{ .kind = .ok, .values = vals, .values_allocated = true };
        },
        .file_selection => {
            if (resp != gtk_mod.GTK_RESPONSE_ACCEPT) return .{ .kind = .cancel };
            if (sp.multiple and !sp.save) {
                const list = s.lib.gtk.gtk_file_chooser_get_filenames(s.dialog);
                defer s.lib.glib.g_slist_free(list);

                var items: std.ArrayList([]u8) = .empty;
                var node = list;
                while (node) |n| : (node = n.next) {
                    if (n.data) |data| {
                        defer s.lib.glib.g_free(data);
                        const cstr: [*:0]u8 = @ptrCast(data);
                        const dup = s.allocator.dupe(u8, std.mem.span(cstr)) catch {
                            for (items.items) |it| s.allocator.free(it);
                            items.deinit(s.allocator);
                            return .{ .kind = .err, .error_message = "out of memory" };
                        };
                        items.append(s.allocator, dup) catch {
                            s.allocator.free(dup);
                            for (items.items) |it| s.allocator.free(it);
                            items.deinit(s.allocator);
                            return .{ .kind = .err, .error_message = "out of memory" };
                        };
                    }
                }
                const owned = items.toOwnedSlice(s.allocator) catch {
                    for (items.items) |it| s.allocator.free(it);
                    items.deinit(s.allocator);
                    return .{ .kind = .err, .error_message = "out of memory" };
                };
                return .{ .kind = .ok, .values = owned, .values_allocated = true };
            }
            const cpath = s.lib.gtk.gtk_file_chooser_get_filename(s.dialog) orelse return .{ .kind = .cancel };
            defer s.lib.glib.g_free(cpath);
            const vals = s.allocator.alloc([]u8, 1) catch return .{ .kind = .err, .error_message = "out of memory" };
            vals[0] = s.allocator.dupe(u8, std.mem.span(cpath)) catch {
                s.allocator.free(vals);
                return .{ .kind = .err, .error_message = "out of memory" };
            };
            return .{ .kind = .ok, .values = vals, .values_allocated = true };
        },
        .forms => {
            if (resp != gtk_mod.GTK_RESPONSE_OK) return .{ .kind = .cancel };
            const count = sp.form_fields.len;
            const vals = s.allocator.alloc([]u8, count) catch return .{ .kind = .err, .error_message = "out of memory" };
            var filled: usize = 0;
            errdefer {
                for (vals[0..filled]) |v| s.allocator.free(v);
                s.allocator.free(vals);
            }
            for (sp.form_fields, 0..) |field, idx| {
                const slice: []const u8 = switch (field.kind) {
                    .entry, .password => std.mem.span(s.lib.gtk.gtk_entry_get_text(s.form_widgets[idx])),
                    .combo => blk: {
                        if (s.lib.gtk.gtk_combo_box_text_get_active_text(s.form_widgets[idx])) |cstr| {
                            const dup = s.allocator.dupe(u8, std.mem.span(cstr)) catch {
                                s.lib.glib.g_free(cstr);
                                return .{ .kind = .err, .error_message = "out of memory" };
                            };
                            s.lib.glib.g_free(cstr);
                            vals[idx] = dup;
                            filled += 1;
                            continue;
                        }
                        break :blk "";
                    },
                };
                vals[idx] = s.allocator.dupe(u8, slice) catch {
                    for (vals[0..filled]) |v| {
                        if (sp.hasSensitiveOutput()) std.crypto.secureZero(u8, v);
                        s.allocator.free(v);
                    }
                    s.allocator.free(vals);
                    return .{ .kind = .err, .error_message = "out of memory" };
                };
                filled += 1;
                if (field.kind == .password) {
                    s.lib.gtk.gtk_entry_set_text(s.form_widgets[idx], "");
                }
            }
            return .{ .kind = .ok, .values = vals, .values_allocated = true };
        },
    }
}

fn closeFn(ctx: *anyopaque) void {
    const s: *GtkSession = @ptrCast(@alignCast(ctx));

    s.spinLock();
    s.closed = true;
    const idle_id = s.idle_source_id;
    s.idle_source_id = 0;
    const queued = s.events;
    s.events = .empty;
    s.spinUnlock();

    if (idle_id != 0) _ = s.lib.glib.g_source_remove(idle_id);
    if (s.resize_idle_id != 0) {
        _ = s.lib.glib.g_source_remove(s.resize_idle_id);
        s.resize_idle_id = 0;
    }
    stopPulsate(s);

    var q = queued;
    for (q.items) |ev| {
        if (ev == .text) std.heap.c_allocator.free(ev.text);
    }
    q.deinit(std.heap.c_allocator);

    s.lib.gtk.gtk_widget_destroy(s.dialog);
    if (s.form_widgets.len > 0) s.allocator.free(s.form_widgets);
    s.allocator.destroy(s);
}

const vtable = frontend.Session.VTable{
    .post = postFn,
    .wait = waitFn,
    .close = closeFn,
};

fn configureWindow(lib: *const gtk_mod.Lib, dialog: *GtkWidget, dialog_spec: *const spec.DialogSpec) void {
    const title = dialog_spec.title orelse dialog_spec.mode.defaultTitle();
    lib.gtk.gtk_window_set_title(dialog, title);
    lib.gtk.gtk_window_set_wmclass(dialog, app_id, app_id);
    lib.gtk.gtk_window_set_role(dialog, app_id);
    lib.gtk.gtk_window_set_position(dialog, gtk_mod.GTK_WIN_POS_CENTER);

    if (dialog_spec.mode == .file_selection) {
        // File chooser stays resizable with a sensible default size.
        lib.gtk.gtk_window_set_resizable(dialog, 1);
        const w: i32 = dialog_spec.width orelse 760;
        const h: i32 = dialog_spec.height orelse 520;
        lib.gtk.gtk_window_set_default_size(dialog, w, h);
    } else {
        // Fixed (non-resizable) windows have min == max size, so tiling
        // compositors (niri, sway, etc.) float them automatically with no
        // compositor config required.
        lib.gtk.gtk_window_set_resizable(dialog, 0);
        const default_w: i32 = switch (dialog_spec.mode) {
            .entry, .password, .progress, .forms => 380,
            else => -1,
        };
        const w: i32 = dialog_spec.width orelse default_w;
        const h: i32 = dialog_spec.height orelse -1;
        if (dialog_spec.width != null or dialog_spec.height != null) {
            lib.gtk.gtk_widget_set_size_request(dialog, w, h);
            lib.gtk.gtk_window_set_default_size(dialog, w, h);
        } else if (w > 0 or h > 0) {
            lib.gtk.gtk_widget_set_size_request(dialog, w, h);
        }
    }
}

fn createWrappedLabel(lib: *const gtk_mod.Lib, text: [:0]const u8) *GtkWidget {
    const label = lib.gtk.gtk_label_new(text);
    lib.gtk.gtk_label_set_xalign(label, 0.0);
    lib.gtk.gtk_label_set_line_wrap(label, 1);
    lib.gtk.gtk_label_set_max_width_chars(label, 60);
    return label;
}

fn isExistingDir(path: [*:0]const u8) bool {
    const dir = std.c.opendir(path) orelse return false;
    _ = std.c.closedir(dir);
    return true;
}

fn pathExists(path: [*:0]const u8) bool {
    return std.c.access(path, 0) == 0;
}

fn open(
    _: ?*anyopaque,
    allocator: Allocator,
    dialog_spec: *const spec.DialogSpec,
    _: ?frontend.RuntimeContext,
) frontend.OpenError!frontend.Session {
    var err_buf: [256]u8 = undefined;
    const lib = gtk_mod.Lib.load(&err_buf) catch {
        const msg = std.mem.sliceTo(&err_buf, 0);
        _ = std.c.write(2, "md-dialog: ", 11);
        _ = std.c.write(2, msg.ptr, msg.len);
        _ = std.c.write(2, "\n", 1);
        return error.Unavailable;
    };

    const trace = shouldTraceStartup();
    const start_us = lib.glib.g_get_monotonic_time();

    lib.glib.g_set_prgname(app_id);
    lib.glib.g_set_application_name(app_id);
    lib.gdk.gdk_set_program_class(app_id);

    if (lib.gtk.gtk_init_check(null, null) == 0) {
        const msg = "md-dialog: cannot open display (gtk_init_check failed)\n";
        _ = std.c.write(2, msg.ptr, msg.len);
        return error.Unavailable;
    }

    if (trace) {
        traceMs("gtk_init_check", lib.glib.g_get_monotonic_time() - start_us);
    }

    const session = allocator.create(GtkSession) catch return error.OutOfMemory;
    errdefer allocator.destroy(session);

    var entry_widget: ?*GtkWidget = null;
    var progress_label: ?*GtkWidget = null;
    var progress_bar: ?*GtkWidget = null;
    var form_widgets: []*GtkWidget = &.{};

    const dialog: *GtkWidget = switch (dialog_spec.mode) {
        .info, .warning, .err, .question => blk: {
            const msg_type: c_int = switch (dialog_spec.mode) {
                .info => gtk_mod.GTK_MESSAGE_INFO,
                .warning => gtk_mod.GTK_MESSAGE_WARNING,
                .err => gtk_mod.GTK_MESSAGE_ERROR,
                .question => gtk_mod.GTK_MESSAGE_QUESTION,
                else => unreachable,
            };
            const text: [:0]const u8 = dialog_spec.text orelse "";
            const d = lib.gtk.gtk_message_dialog_new(null, 0, msg_type, gtk_mod.GTK_BUTTONS_NONE, "%s", text.ptr) orelse
                return error.InitFailed;
            if (dialog_spec.mode == .question) {
                _ = lib.gtk.gtk_dialog_add_button(d, dialog_spec.cancel_label orelse "_No", gtk_mod.GTK_RESPONSE_CANCEL);
                _ = lib.gtk.gtk_dialog_add_button(d, dialog_spec.ok_label orelse "_Yes", gtk_mod.GTK_RESPONSE_OK);
            } else {
                _ = lib.gtk.gtk_dialog_add_button(d, "_OK", gtk_mod.GTK_RESPONSE_OK);
            }
            lib.gtk.gtk_dialog_set_default_response(d, gtk_mod.GTK_RESPONSE_OK);
            break :blk d;
        },
        .password, .entry => blk: {
            const is_pw = dialog_spec.mode == .password;
            const d = lib.gtk.gtk_dialog_new() orelse return error.InitFailed;
            _ = lib.gtk.gtk_dialog_add_button(d, "_Cancel", gtk_mod.GTK_RESPONSE_CANCEL);
            _ = lib.gtk.gtk_dialog_add_button(d, "_OK", gtk_mod.GTK_RESPONSE_OK);
            lib.gtk.gtk_dialog_set_default_response(d, gtk_mod.GTK_RESPONSE_OK);

            const content = lib.gtk.gtk_dialog_get_content_area(d);
            lib.gtk.gtk_container_set_border_width(content, 12);
            lib.gtk.gtk_box_set_spacing(content, 8);

            const label_text: ?[:0]const u8 = if (dialog_spec.text) |t|
                t
            else if (is_pw)
                "Type your password"
            else
                null;
            if (label_text) |t| {
                lib.gtk.gtk_box_pack_start(content, createWrappedLabel(&lib, t), 0, 0, 0);
            }
            const e = lib.gtk.gtk_entry_new();
            lib.gtk.gtk_widget_set_hexpand(e, 1);
            lib.gtk.gtk_entry_set_activates_default(e, 1);
            if (is_pw or dialog_spec.hide_text) {
                lib.gtk.gtk_entry_set_visibility(e, 0);
            }
            if (!is_pw) {
                if (dialog_spec.entry_text) |dt| lib.gtk.gtk_entry_set_text(e, dt);
            }
            lib.gtk.gtk_box_pack_start(content, e, 0, 0, 0);
            entry_widget = e;
            break :blk d;
        },
        .progress => blk: {
            const d = lib.gtk.gtk_dialog_new() orelse return error.InitFailed;
            if (!dialog_spec.no_cancel) {
                _ = lib.gtk.gtk_dialog_add_button(d, "_Cancel", gtk_mod.GTK_RESPONSE_CANCEL);
            }
            _ = lib.gtk.gtk_dialog_add_button(d, "_OK", gtk_mod.GTK_RESPONSE_OK);
            lib.gtk.gtk_dialog_set_response_sensitive(d, gtk_mod.GTK_RESPONSE_OK, 0);
            lib.gtk.gtk_dialog_set_default_response(d, gtk_mod.GTK_RESPONSE_OK);

            const content = lib.gtk.gtk_dialog_get_content_area(d);
            lib.gtk.gtk_container_set_border_width(content, 12);
            lib.gtk.gtk_box_set_spacing(content, 8);

            const lbl = createWrappedLabel(&lib, dialog_spec.text orelse "Running...");
            lib.gtk.gtk_box_pack_start(content, lbl, 0, 0, 0);

            const bar = lib.gtk.gtk_progress_bar_new();
            lib.gtk.gtk_widget_set_hexpand(bar, 1);
            lib.gtk.gtk_progress_bar_set_fraction(bar, @as(f64, @floatFromInt(dialog_spec.percentage)) / 100.0);
            lib.gtk.gtk_progress_bar_set_show_text(bar, 0);
            lib.gtk.gtk_box_pack_start(content, bar, 0, 0, 0);

            progress_label = lbl;
            progress_bar = bar;
            break :blk d;
        },
        .file_selection => blk: {
            const action: c_int = if (dialog_spec.directory and dialog_spec.save)
                gtk_mod.GTK_FILE_CHOOSER_ACTION_CREATE_FOLDER
            else if (dialog_spec.directory)
                gtk_mod.GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER
            else if (dialog_spec.save)
                gtk_mod.GTK_FILE_CHOOSER_ACTION_SAVE
            else
                gtk_mod.GTK_FILE_CHOOSER_ACTION_OPEN;

            const accept_label: [*:0]const u8 = if (dialog_spec.save) "_Save" else "_Open";
            const title: [:0]const u8 = dialog_spec.title orelse if (dialog_spec.directory)
                "Select a directory"
            else if (dialog_spec.save)
                "Save file"
            else
                "Select a file";

            const d = lib.gtk.gtk_file_chooser_dialog_new(
                title.ptr,
                null,
                action,
                @as([*:0]const u8, "_Cancel"),
                @as(c_int, gtk_mod.GTK_RESPONSE_CANCEL),
                accept_label,
                @as(c_int, gtk_mod.GTK_RESPONSE_ACCEPT),
                @as(?[*:0]const u8, null),
            ) orelse return error.InitFailed;

            if (dialog_spec.multiple and !dialog_spec.save) {
                lib.gtk.gtk_file_chooser_set_select_multiple(d, 1);
            }
            if (dialog_spec.confirm_overwrite) {
                lib.gtk.gtk_file_chooser_set_do_overwrite_confirmation(d, 1);
            }
            if (dialog_spec.filename) |fname| {
                if (isExistingDir(fname.ptr) or (fname.len > 0 and fname[fname.len - 1] == '/')) {
                    _ = lib.gtk.gtk_file_chooser_set_current_folder(d, fname.ptr);
                } else if (dialog_spec.save) {
                    const parts = spec.splitFilename(fname);
                    if (parts.dir) |dir| {
                        if (allocator.dupeSentinel(u8, dir, 0)) |dir_z| {
                            defer allocator.free(dir_z);
                            if (isExistingDir(dir_z.ptr)) _ = lib.gtk.gtk_file_chooser_set_current_folder(d, dir_z.ptr);
                        } else |_| {}
                    }
                    if (parts.base) |base| {
                        if (allocator.dupeSentinel(u8, base, 0)) |base_z| {
                            defer allocator.free(base_z);
                            lib.gtk.gtk_file_chooser_set_current_name(d, base_z.ptr);
                        } else |_| {}
                    }
                } else if (pathExists(fname.ptr)) {
                    _ = lib.gtk.gtk_file_chooser_set_filename(d, fname.ptr);
                } else {
                    const parts = spec.splitFilename(fname);
                    if (parts.dir) |dir| {
                        if (allocator.dupeSentinel(u8, dir, 0)) |dir_z| {
                            defer allocator.free(dir_z);
                            if (isExistingDir(dir_z.ptr)) _ = lib.gtk.gtk_file_chooser_set_current_folder(d, dir_z.ptr);
                        } else |_| {}
                    }
                }
            }
            break :blk d;
        },
        .forms => blk: {
            const d = lib.gtk.gtk_dialog_new() orelse return error.InitFailed;
            errdefer lib.gtk.gtk_widget_destroy(d);
            _ = lib.gtk.gtk_dialog_add_button(d, "_Cancel", gtk_mod.GTK_RESPONSE_CANCEL);
            _ = lib.gtk.gtk_dialog_add_button(d, "_OK", gtk_mod.GTK_RESPONSE_OK);
            lib.gtk.gtk_dialog_set_default_response(d, gtk_mod.GTK_RESPONSE_OK);

            const content = lib.gtk.gtk_dialog_get_content_area(d);
            lib.gtk.gtk_container_set_border_width(content, 12);
            lib.gtk.gtk_box_set_spacing(content, 10);

            if (dialog_spec.text) |t| {
                lib.gtk.gtk_box_pack_start(content, createWrappedLabel(&lib, t), 0, 0, 0);
            }

            const grid = lib.gtk.gtk_grid_new();
            lib.gtk.gtk_grid_set_row_spacing(grid, 8);
            lib.gtk.gtk_grid_set_column_spacing(grid, 12);
            lib.gtk.gtk_box_pack_start(content, grid, 1, 1, 0);

            const widgets = allocator.alloc(*GtkWidget, dialog_spec.form_fields.len) catch return error.OutOfMemory;
            for (dialog_spec.form_fields, 0..) |field, idx| {
                const row: c_int = @intCast(idx);
                const lbl = lib.gtk.gtk_label_new(field.label);
                lib.gtk.gtk_label_set_xalign(lbl, 0.0);
                lib.gtk.gtk_grid_attach(grid, lbl, 0, row, 1, 1);

                const w = switch (field.kind) {
                    .entry => eblk: {
                        const e = lib.gtk.gtk_entry_new();
                        lib.gtk.gtk_widget_set_hexpand(e, 1);
                        lib.gtk.gtk_entry_set_activates_default(e, 1);
                        break :eblk e;
                    },
                    .password => eblk: {
                        const e = lib.gtk.gtk_entry_new();
                        lib.gtk.gtk_widget_set_hexpand(e, 1);
                        lib.gtk.gtk_entry_set_visibility(e, 0);
                        lib.gtk.gtk_entry_set_activates_default(e, 1);
                        break :eblk e;
                    },
                    .combo => cblk: {
                        const c = lib.gtk.gtk_combo_box_text_new();
                        lib.gtk.gtk_widget_set_hexpand(c, 1);
                        for (field.combo_values) |v| {
                            lib.gtk.gtk_combo_box_text_append_text(c, v);
                        }
                        if (field.combo_values.len > 0) lib.gtk.gtk_combo_box_set_active(c, 0);
                        break :cblk c;
                    },
                };
                lib.gtk.gtk_grid_attach(grid, w, 1, row, 1, 1);
                widgets[idx] = w;
            }
            form_widgets = widgets;
            break :blk d;
        },
    };

    configureWindow(&lib, dialog, dialog_spec);

    session.* = .{
        .allocator = allocator,
        .lib = lib,
        .spec_ref = dialog_spec,
        .dialog = dialog,
        .entry = entry_widget,
        .progress_label = progress_label,
        .progress_bar = progress_bar,
        .form_widgets = form_widgets,
        .start_us = start_us,
        .trace_startup = trace,
    };

    return .{ .ctx = session, .vtable = &vtable };
}
