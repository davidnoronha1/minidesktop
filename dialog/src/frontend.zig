const std = @import("std");
const Allocator = std.mem.Allocator;
const spec = @import("spec.zig");

/// Events pushed from the core to an open frontend session.
/// Implementations must make `post()` thread-safe: the core's timeout and
/// progress-reader threads call it concurrently with `wait()`.
pub const Event = union(enum) {
    /// Update progress bar percentage (0.0..100.0).
    progress_percent: f64,
    /// Update progress status label text (valid only during the call; copy if retained).
    progress_text: []const u8,
    /// Stdin hit EOF. When `auto_close` is false the frontend should mark
    /// progress complete and enable the OK button.
    progress_eof: struct { auto_close: bool },
    /// Core requests closing the dialog with an OK result (e.g. --progress --auto-close).
    finish,
    /// Core deadline expired; frontend must unblock `wait()` and return `.timed_out`.
    timeout,
    /// Core requests immediate dismissal (cancellation/cleanup).
    close,
};

/// Unformatted user outcome reported by `Session.wait()`.
/// The core owns formatting, separator joining, exit-code mapping, and
/// zeroing sensitive buffers.
pub const RawResult = struct {
    kind: Kind,
    /// Raw field values (unformatted, no trailing newline, no separator applied).
    /// Empty for message/question/progress dialogs.
    /// Single element for --entry / --password / single --file-selection.
    /// Ordered elements for --forms and --file-selection --multiple.
    values: [][]u8 = &.{},
    /// Error message when `kind == .err`.
    error_message: ?[]const u8 = null,
    /// Whether `values` came from the caller-supplied allocator.
    values_allocated: bool = false,
    /// Whether `error_message` came from the caller-supplied allocator.
    error_allocated: bool = false,

    pub const Kind = enum {
        ok,
        cancel,
        timed_out,
        err,
    };

    pub fn deinit(self: *RawResult, allocator: Allocator, sensitive: bool) void {
        if (self.values_allocated) {
            for (self.values) |val| {
                if (sensitive) std.crypto.secureZero(u8, val);
                allocator.free(val);
            }
            if (self.values.len > 0) allocator.free(self.values);
        }
        if (self.error_allocated) {
            if (self.error_message) |msg| allocator.free(msg);
        }
        self.values = &.{};
        self.error_message = null;
    }
};

/// An open dialog session owned by the core.
/// Lifecycle: `open -> (optional post calls from worker threads) -> wait -> close`.
pub const Session = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Thread-safe event delivery from core threads to the frontend UI loop.
        post: *const fn (ctx: *anyopaque, event: Event) void,
        /// Block until the user finishes, the window closes, or a core event
        /// (`finish`, `timeout`, `close`) ends the session.
        wait: *const fn (ctx: *anyopaque) RawResult,
        /// Release all frontend resources associated with this session.
        close: *const fn (ctx: *anyopaque) void,
    };

    pub fn post(self: Session, event: Event) void {
        self.vtable.post(self.ctx, event);
    }

    pub fn wait(self: Session) RawResult {
        return self.vtable.wait(self.ctx);
    }

    pub fn close(self: Session) void {
        self.vtable.close(self.ctx);
    }
};

pub const OpenError = error{
    Unavailable,
    InitFailed,
    OutOfMemory,
};

/// Runtime context supplied by `main` to frontends that need standard I/O or
/// environment variables. Free of GTK, aerogel, and POSIX types.
pub const RuntimeContext = struct {
    io: std.Io,
    environ_map: *const std.process.Environ.Map,
};

/// Frontend factory interface.
pub const Frontend = struct {
    name: []const u8,
    ctx: ?*anyopaque = null,
    openFn: *const fn (
        ctx: ?*anyopaque,
        allocator: Allocator,
        dialog_spec: *const spec.DialogSpec,
        runtime: ?RuntimeContext,
    ) OpenError!Session,

    pub fn open(
        self: Frontend,
        allocator: Allocator,
        dialog_spec: *const spec.DialogSpec,
        runtime: ?RuntimeContext,
    ) OpenError!Session {
        return self.openFn(self.ctx, allocator, dialog_spec, runtime);
    }
};
