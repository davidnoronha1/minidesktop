const std = @import("std");

pub const GtkWidget = opaque {};
pub const gboolean = c_int;
pub const GSourceFunc = *const fn (user_data: ?*anyopaque) callconv(.c) gboolean;

pub const GSList = extern struct {
    data: ?*anyopaque,
    next: ?*GSList,
};

// GtkDialogFlags
pub const GTK_DIALOG_MODAL: c_int = 1 << 0;
pub const GTK_DIALOG_DESTROY_WITH_PARENT: c_int = 1 << 1;

// GtkResponseType
pub const GTK_RESPONSE_NONE: c_int = -1;
pub const GTK_RESPONSE_REJECT: c_int = -2;
pub const GTK_RESPONSE_ACCEPT: c_int = -3;
pub const GTK_RESPONSE_DELETE_EVENT: c_int = -4;
pub const GTK_RESPONSE_OK: c_int = -5;
pub const GTK_RESPONSE_CANCEL: c_int = -6;
pub const GTK_RESPONSE_CLOSE: c_int = -7;
pub const GTK_RESPONSE_YES: c_int = -8;
pub const GTK_RESPONSE_NO: c_int = -9;

// GtkMessageType
pub const GTK_MESSAGE_INFO: c_int = 0;
pub const GTK_MESSAGE_WARNING: c_int = 1;
pub const GTK_MESSAGE_QUESTION: c_int = 2;
pub const GTK_MESSAGE_ERROR: c_int = 3;

// GtkButtonsType
pub const GTK_BUTTONS_NONE: c_int = 0;
pub const GTK_BUTTONS_OK: c_int = 1;

// GtkFileChooserAction
pub const GTK_FILE_CHOOSER_ACTION_OPEN: c_int = 0;
pub const GTK_FILE_CHOOSER_ACTION_SAVE: c_int = 1;
pub const GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER: c_int = 2;
pub const GTK_FILE_CHOOSER_ACTION_CREATE_FOLDER: c_int = 3;

// GtkOrientation
pub const GTK_ORIENTATION_HORIZONTAL: c_int = 0;
pub const GTK_ORIENTATION_VERTICAL: c_int = 1;

// GtkWindowPosition
pub const GTK_WIN_POS_CENTER: c_int = 1;

// GLib source return values
pub const G_SOURCE_REMOVE: gboolean = 0;
pub const G_SOURCE_CONTINUE: gboolean = 1;

pub const GtkFns = struct {
    gtk_init_check: *const fn (argc: ?*c_int, argv: ?*[*][*:0]u8) callconv(.c) gboolean,
    gtk_dialog_new: *const fn () callconv(.c) ?*GtkWidget,
    gtk_dialog_add_button: *const fn (dialog: *GtkWidget, button_text: [*:0]const u8, response_id: c_int) callconv(.c) ?*GtkWidget,
    gtk_dialog_get_content_area: *const fn (dialog: *GtkWidget) callconv(.c) *GtkWidget,
    gtk_dialog_run: *const fn (dialog: *GtkWidget) callconv(.c) c_int,
    gtk_dialog_response: *const fn (dialog: *GtkWidget, response_id: c_int) callconv(.c) void,
    gtk_dialog_set_default_response: *const fn (dialog: *GtkWidget, response_id: c_int) callconv(.c) void,
    gtk_dialog_set_response_sensitive: *const fn (dialog: *GtkWidget, response_id: c_int, setting: gboolean) callconv(.c) void,
    gtk_message_dialog_new: *const fn (parent: ?*GtkWidget, flags: c_int, msg_type: c_int, buttons: c_int, message_format: [*:0]const u8, ...) callconv(.c) ?*GtkWidget,
    gtk_file_chooser_dialog_new: *const fn (title: ?[*:0]const u8, parent: ?*GtkWidget, action: c_int, first_button_text: ?[*:0]const u8, ...) callconv(.c) ?*GtkWidget,
    gtk_file_chooser_get_filename: *const fn (chooser: *GtkWidget) callconv(.c) ?[*:0]u8,
    gtk_file_chooser_get_filenames: *const fn (chooser: *GtkWidget) callconv(.c) ?*GSList,
    gtk_file_chooser_set_filename: *const fn (chooser: *GtkWidget, filename: [*:0]const u8) callconv(.c) gboolean,
    gtk_file_chooser_set_current_folder: *const fn (chooser: *GtkWidget, filename: [*:0]const u8) callconv(.c) gboolean,
    gtk_file_chooser_set_current_name: *const fn (chooser: *GtkWidget, name: [*:0]const u8) callconv(.c) void,
    gtk_file_chooser_set_select_multiple: *const fn (chooser: *GtkWidget, select_multiple: gboolean) callconv(.c) void,
    gtk_file_chooser_set_do_overwrite_confirmation: *const fn (chooser: *GtkWidget, do_overwrite_confirmation: gboolean) callconv(.c) void,
    gtk_window_set_title: *const fn (window: *GtkWidget, title: [*:0]const u8) callconv(.c) void,
    gtk_window_set_default_size: *const fn (window: *GtkWidget, width: c_int, height: c_int) callconv(.c) void,
    gtk_window_resize: *const fn (window: *GtkWidget, width: c_int, height: c_int) callconv(.c) void,
    gtk_window_set_resizable: *const fn (window: *GtkWidget, resizable: gboolean) callconv(.c) void,
    gtk_window_set_wmclass: *const fn (window: *GtkWidget, wmclass_name: [*:0]const u8, wmclass_class: [*:0]const u8) callconv(.c) void,
    gtk_window_set_role: *const fn (window: *GtkWidget, role: [*:0]const u8) callconv(.c) void,
    gtk_window_set_position: *const fn (window: *GtkWidget, position: c_int) callconv(.c) void,
    gtk_widget_show_all: *const fn (widget: *GtkWidget) callconv(.c) void,
    gtk_widget_destroy: *const fn (widget: *GtkWidget) callconv(.c) void,
    gtk_widget_grab_focus: *const fn (widget: *GtkWidget) callconv(.c) void,
    gtk_widget_set_hexpand: *const fn (widget: *GtkWidget, expand: gboolean) callconv(.c) void,
    gtk_widget_set_size_request: *const fn (widget: *GtkWidget, width: c_int, height: c_int) callconv(.c) void,
    gtk_widget_set_margin_top: *const fn (widget: *GtkWidget, margin: c_int) callconv(.c) void,
    gtk_widget_set_margin_bottom: *const fn (widget: *GtkWidget, margin: c_int) callconv(.c) void,
    gtk_widget_set_margin_start: *const fn (widget: *GtkWidget, margin: c_int) callconv(.c) void,
    gtk_widget_set_margin_end: *const fn (widget: *GtkWidget, margin: c_int) callconv(.c) void,
    gtk_container_set_border_width: *const fn (container: *GtkWidget, border_width: c_uint) callconv(.c) void,
    gtk_box_pack_start: *const fn (box: *GtkWidget, child: *GtkWidget, expand: gboolean, fill: gboolean, padding: c_uint) callconv(.c) void,
    gtk_box_set_spacing: *const fn (box: *GtkWidget, spacing: c_int) callconv(.c) void,
    gtk_grid_new: *const fn () callconv(.c) *GtkWidget,
    gtk_grid_attach: *const fn (grid: *GtkWidget, child: *GtkWidget, left: c_int, top: c_int, width: c_int, height: c_int) callconv(.c) void,
    gtk_grid_set_row_spacing: *const fn (grid: *GtkWidget, spacing: c_uint) callconv(.c) void,
    gtk_grid_set_column_spacing: *const fn (grid: *GtkWidget, spacing: c_uint) callconv(.c) void,
    gtk_label_new: *const fn (str: ?[*:0]const u8) callconv(.c) *GtkWidget,
    gtk_label_set_text: *const fn (label: *GtkWidget, str: [*:0]const u8) callconv(.c) void,
    gtk_label_set_xalign: *const fn (label: *GtkWidget, xalign: f32) callconv(.c) void,
    gtk_label_set_line_wrap: *const fn (label: *GtkWidget, wrap: gboolean) callconv(.c) void,
    gtk_label_set_max_width_chars: *const fn (label: *GtkWidget, n_chars: c_int) callconv(.c) void,
    gtk_entry_new: *const fn () callconv(.c) *GtkWidget,
    gtk_entry_set_text: *const fn (entry: *GtkWidget, text: [*:0]const u8) callconv(.c) void,
    gtk_entry_get_text: *const fn (entry: *GtkWidget) callconv(.c) [*:0]const u8,
    gtk_entry_set_visibility: *const fn (entry: *GtkWidget, visible: gboolean) callconv(.c) void,
    gtk_entry_set_activates_default: *const fn (entry: *GtkWidget, setting: gboolean) callconv(.c) void,
    gtk_progress_bar_new: *const fn () callconv(.c) *GtkWidget,
    gtk_progress_bar_set_fraction: *const fn (pbar: *GtkWidget, fraction: f64) callconv(.c) void,
    gtk_progress_bar_pulse: *const fn (pbar: *GtkWidget) callconv(.c) void,
    gtk_progress_bar_set_show_text: *const fn (pbar: *GtkWidget, show_text: gboolean) callconv(.c) void,
    gtk_combo_box_text_new: *const fn () callconv(.c) *GtkWidget,
    gtk_combo_box_text_append_text: *const fn (combo_box: *GtkWidget, text: [*:0]const u8) callconv(.c) void,
    gtk_combo_box_text_get_active_text: *const fn (combo_box: *GtkWidget) callconv(.c) ?[*:0]u8,
    gtk_combo_box_set_active: *const fn (combo_box: *GtkWidget, index: c_int) callconv(.c) void,
};

pub const GdkFns = struct {
    gdk_set_program_class: *const fn (program_class: [*:0]const u8) callconv(.c) void,
};

pub const GObjectFns = struct {
    g_signal_connect_data: *const fn (
        instance: *anyopaque,
        detailed_signal: [*:0]const u8,
        c_handler: *const anyopaque,
        data: ?*anyopaque,
        destroy_data: ?*const anyopaque,
        connect_flags: c_uint,
    ) callconv(.c) c_ulong,
};

pub const GLibFns = struct {
    g_set_prgname: *const fn (prgname: [*:0]const u8) callconv(.c) void,
    g_set_application_name: *const fn (application_name: [*:0]const u8) callconv(.c) void,
    g_timeout_add: *const fn (interval: c_uint, function: GSourceFunc, data: ?*anyopaque) callconv(.c) c_uint,
    g_idle_add: *const fn (function: GSourceFunc, data: ?*anyopaque) callconv(.c) c_uint,
    g_source_remove: *const fn (tag: c_uint) callconv(.c) gboolean,
    g_free: *const fn (mem: ?*anyopaque) callconv(.c) void,
    g_slist_free: *const fn (list: ?*GSList) callconv(.c) void,
    g_get_monotonic_time: *const fn () callconv(.c) i64,
};

pub const Lib = struct {
    gtk_handle: *anyopaque,
    gdk_handle: *anyopaque,
    gobject_handle: *anyopaque,
    glib_handle: *anyopaque,
    gtk: GtkFns,
    gdk: GdkFns,
    gobject: GObjectFns,
    glib: GLibFns,

    pub const LoadError = error{
        LibraryNotFound,
        SymbolNotFound,
    };

    pub fn load(err_buf: *[256]u8) LoadError!Lib {
        const gtk_handle = openLib("libgtk-3.so.0", err_buf) orelse return error.LibraryNotFound;
        const gdk_handle = openLib("libgdk-3.so.0", err_buf) orelse return error.LibraryNotFound;
        const gobject_handle = openLib("libgobject-2.0.so.0", err_buf) orelse return error.LibraryNotFound;
        const glib_handle = openLib("libglib-2.0.so.0", err_buf) orelse return error.LibraryNotFound;

        return .{
            .gtk_handle = gtk_handle,
            .gdk_handle = gdk_handle,
            .gobject_handle = gobject_handle,
            .glib_handle = glib_handle,
            .gtk = loadStruct(GtkFns, gtk_handle, err_buf) orelse return error.SymbolNotFound,
            .gdk = loadStruct(GdkFns, gdk_handle, err_buf) orelse return error.SymbolNotFound,
            .gobject = loadStruct(GObjectFns, gobject_handle, err_buf) orelse return error.SymbolNotFound,
            .glib = loadStruct(GLibFns, glib_handle, err_buf) orelse return error.SymbolNotFound,
        };
    }

    pub fn signalConnect(
        self: *const Lib,
        instance: *GtkWidget,
        signal_name: [*:0]const u8,
        handler: *const anyopaque,
        data: ?*anyopaque,
    ) void {
        _ = self.gobject.g_signal_connect_data(@ptrCast(instance), signal_name, handler, data, null, 0);
    }
};

fn openLib(name: [*:0]const u8, err_buf: *[256]u8) ?*anyopaque {
    return std.c.dlopen(name, .{ .LAZY = true }) orelse {
        _ = std.fmt.bufPrint(err_buf, "failed to load {s}: GTK3 runtime is required", .{std.mem.span(name)}) catch {};
        return null;
    };
}

fn loadStruct(comptime T: type, handle: *anyopaque, err_buf: *[256]u8) ?T {
    var result: T = undefined;
    inline for (@typeInfo(T).@"struct".field_names) |field_name| {
        const ptr = @call(.never_tail, std.c.dlsym, .{ handle, field_name.ptr }) orelse {
            _ = std.fmt.bufPrint(err_buf, "missing required GTK/GLib symbol: {s}", .{field_name}) catch {};
            return null;
        };
        @field(result, field_name) = @ptrCast(@alignCast(ptr));
    }
    return result;
}
