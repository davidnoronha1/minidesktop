//! The popout panels: small windows under the right end of the bar, one open at a time.
//! md-layer-proxy turns each into a layer surface by its app_id (see proxy_cfg.zig), so each
//! panel needs its own URL path. A panel is open for as long as the thread that asked the
//! daemon for its window keeps that connection.

const std = @import("std");
const Allocator = std.mem.Allocator;
const aerogel = @import("aerogel");

pub const Panel = enum {
    bluetooth,
    audio,
    brightness,
    battery,
    cpu,
    memory,
    vram,

    pub fn path(self: Panel) []const u8 {
        return switch (self) {
            inline else => |tag| "/md-bar-" ++ @tagName(tag) ++ ".html",
        };
    }

    pub fn fromPath(text: []const u8) ?Panel {
        for (std.enums.values(Panel)) |panel| {
            if (std.mem.eql(u8, text, panel.path())) return panel;
        }
        return null;
    }

    /// Opened and closed by hovering, so it must never take the keyboard.
    pub fn onHover(self: Panel) bool {
        return switch (self) {
            .cpu, .memory, .vram => true,
            else => false,
        };
    }

    pub fn size(self: Panel) struct { w: u32, h: u32 } {
        return switch (self) {
            .bluetooth => .{ .w = 360, .h = 440 },
            .audio => .{ .w = 360, .h = 420 },
            .brightness => .{ .w = 300, .h = 84 },
            .battery => .{ .w = 340, .h = 420 },
            .cpu, .memory, .vram => .{ .w = 340, .h = 200 },
        };
    }
};

/// A click on the bar takes the keyboard from an open panel, which closes itself before the
/// click arrives. A panel that closed this recently counts as still open.
const just_closed_ms = 500;

/// Owned by its thread's slot in `Panels`; `done` says the thread no longer touches it.
const Window = struct {
    panel: Panel,
    thread: std.Thread = undefined,
    close: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    /// Set before `done`.
    closed_at: i64 = 0,
};

/// Used only from the HTTP server's thread, except `deinit` after the server has stopped.
pub const Panels = struct {
    init: std.process.Init,
    port: u16,
    wrapper: []const u8,
    browser_args: []const u8,
    windows: std.ArrayList(*Window) = .empty,

    /// Open `panel`, closing any other; if it is already open, close it.
    pub fn toggle(self: *Panels, panel: Panel) !void {
        const now = self.milliseconds();
        var was_open = false;
        for (self.windows.items) |w| {
            // Already told to close by an earlier toggle.
            if (w.close.load(.acquire)) continue;
            if (w.done.load(.acquire) and now - w.closed_at > just_closed_ms) continue;
            if (w.panel == panel) was_open = true;
            w.close.store(true, .release);
        }
        self.reap();
        if (!was_open) try self.open(panel);
    }

    /// Hovering opens a panel, replacing another hovered one, but never takes over from one
    /// that was opened by a click.
    pub fn show(self: *Panels, panel: Panel) !void {
        self.reap();
        for (self.windows.items) |w| {
            if (w.close.load(.acquire) or w.done.load(.acquire)) continue;
            if (w.panel == panel or !w.panel.onHover()) return;
        }
        for (self.windows.items) |w| w.close.store(true, .release);
        try self.open(panel);
    }

    pub fn hide(self: *Panels, panel: Panel) void {
        for (self.windows.items) |w| {
            if (w.panel == panel) w.close.store(true, .release);
        }
        self.reap();
    }

    fn open(self: *Panels, panel: Panel) !void {
        const gpa = self.init.gpa;
        const window = try gpa.create(Window);
        errdefer gpa.destroy(window);
        window.* = .{ .panel = panel };
        try self.windows.ensureUnusedCapacity(gpa, 1);
        window.thread = try std.Thread.spawn(.{}, run, .{ self, window });
        self.windows.appendAssumeCapacity(window);
    }

    fn run(self: *Panels, window: *Window) void {
        defer {
            window.closed_at = self.milliseconds();
            window.done.store(true, .release);
        }
        var buf: [128]u8 = undefined;
        const url = std.fmt.bufPrint(&buf, "http://localhost:{d}{s}", .{ self.port, window.panel.path() }) catch return;
        _ = aerogel.client.openWindow(self.init, .{
            .url = url,
            .browser_wrapper = self.wrapper,
            .browser_args = self.browser_args,
            .stop_flag = &window.close,
        }) catch |err| {
            std.log.warn("panel {s}: {s}", .{ @tagName(window.panel), @errorName(err) });
        };
    }

    fn milliseconds(self: *const Panels) i64 {
        return std.Io.Timestamp.now(self.init.io, .awake).toMilliseconds();
    }

    /// Free the threads of windows that have closed.
    fn reap(self: *Panels) void {
        var i: usize = 0;
        while (i < self.windows.items.len) {
            const w = self.windows.items[i];
            if (!w.done.load(.acquire)) {
                i += 1;
                continue;
            }
            w.thread.join();
            self.init.gpa.destroy(w);
            _ = self.windows.swapRemove(i);
        }
    }

    pub fn deinit(self: *Panels) void {
        for (self.windows.items) |w| w.close.store(true, .release);
        for (self.windows.items) |w| {
            w.thread.join();
            self.init.gpa.destroy(w);
        }
        self.windows.deinit(self.init.gpa);
    }
};
