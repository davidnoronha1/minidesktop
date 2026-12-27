const std = @import("std");
const auth = @import("auth.zig");
const Keyboard = @This();

const Context = opaque {};
const Keymap = opaque {};
const State = opaque {};
extern fn xkb_context_new(c_uint) ?*Context;
extern fn xkb_context_unref(*Context) void;
extern fn xkb_keymap_new_from_buffer(*Context, [*]const u8, usize, c_uint, c_uint) ?*Keymap;
extern fn xkb_keymap_unref(*Keymap) void;
extern fn xkb_state_new(*Keymap) ?*State;
extern fn xkb_state_unref(*State) void;
extern fn xkb_state_update_mask(*State, u32, u32, u32, u32, u32, u32) u32;
extern fn xkb_state_key_get_one_sym(*State, u32) u32;
extern fn xkb_state_key_get_utf8(*State, u32, [*]u8, usize) c_int;
extern fn xkb_state_mod_name_is_active(*State, [*:0]const u8, u32) c_int;

const ComposeTable = opaque {};
const Compose = opaque {};
extern fn xkb_compose_table_new_from_locale(*Context, [*:0]const u8, c_uint) ?*ComposeTable;
extern fn xkb_compose_table_unref(*ComposeTable) void;
extern fn xkb_compose_state_new(*ComposeTable, c_uint) ?*Compose;
extern fn xkb_compose_state_unref(*Compose) void;
extern fn xkb_compose_state_reset(*Compose) void;
extern fn xkb_compose_state_feed(*Compose, u32) c_int;
extern fn xkb_compose_state_get_status(*Compose) c_int;
extern fn xkb_compose_state_get_utf8(*Compose, [*]u8, usize) c_int;

secret: *auth.Secret,
locale: [:0]const u8 = "C",
compose: ?*Compose = null,
state: ?*State = null,
caps: bool = false,
length: usize = 0,
overflow: bool = false,

pub fn clear(self: *Keyboard) void {
    if (self.compose) |compose| xkb_compose_state_reset(compose);
    std.crypto.secureZero(u8, self.secret);
    self.length = 0;
    self.overflow = false;
}

pub fn reset(self: *Keyboard) void {
    self.clear();
    if (self.state) |state| xkb_state_unref(state);
    if (self.compose) |compose| xkb_compose_state_unref(compose);
    self.* = .{ .locale = self.locale, .secret = self.secret };
}

pub fn keymap(self: *Keyboard, fd: c_int, format: u32, size: u32) !void {
    self.reset();
    if (format != 1 or size < 2 or size > 16 * 1024 * 1024) return error.InvalidKeymap;
    const bytes = try std.posix.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
    defer std.posix.munmap(bytes);
    // Accept both the exact XKB text length and a size including a trailing NUL.
    const len = if (bytes[size - 1] == 0) size - 1 else size;
    std.log.debug("XKB keymap: {d} bytes, text length {d}", .{ size, len });
    const ctx = xkb_context_new(0) orelse return error.NoXkb;
    defer xkb_context_unref(ctx);
    const map = xkb_keymap_new_from_buffer(ctx, bytes.ptr, len, 1, 0) orelse return error.InvalidKeymap;
    defer xkb_keymap_unref(map);
    self.state = xkb_state_new(map) orelse return error.NoXkb;
    if (xkb_compose_table_new_from_locale(ctx, self.locale.ptr, 0)) |table| {
        defer xkb_compose_table_unref(table);
        self.compose = xkb_compose_state_new(table, 0);
    }
}

pub fn modifiers(self: *Keyboard, depressed: u32, latched: u32, locked: u32, group: u32) void {
    const state = self.state orelse return;
    _ = xkb_state_update_mask(state, depressed, latched, locked, 0, 0, group);
    self.caps = xkb_state_mod_name_is_active(state, "Lock", 8) > 0;
}

pub fn press(self: *Keyboard, key: u32) enum { none, edit, submit } {
    const state = self.state orelse return .none;
    const code = key + 8;
    const sym = xkb_state_key_get_one_sym(state, code);
    switch (sym) {
        0xff0d, 0xff8d => return if (self.length != 0 and !self.overflow) .submit else .none,
        0xff1b => self.clear(),
        0xff08 => {
            if (self.compose) |compose| xkb_compose_state_reset(compose);
            if (self.overflow) self.clear() else while (self.length > 0) {
                self.length -= 1;
                const continuation = self.secret[self.length] & 0xc0 == 0x80;
                self.secret[self.length] = 0;
                if (!continuation) break;
            }
        },
        else => {
            if (self.overflow) return .none;
            const tail = self.secret[self.length..];
            const n = text: {
                if (self.compose) |compose| {
                    _ = xkb_compose_state_feed(compose, sym);
                    switch (xkb_compose_state_get_status(compose)) {
                        1 => return .edit, // composing
                        2 => {
                            const len = xkb_compose_state_get_utf8(compose, tail.ptr, tail.len);
                            xkb_compose_state_reset(compose);
                            break :text len;
                        },
                        3 => {
                            xkb_compose_state_reset(compose);
                            return .none;
                        },
                        else => {},
                    }
                }
                break :text xkb_state_key_get_utf8(state, code, tail.ptr, tail.len);
            };
            if (n <= 0) return .none;
            if (n >= tail.len) {
                self.clear();
                self.overflow = true;
            } else if (tail[0] < 32 or tail[0] == 127) {
                const clear_line = tail[0] == 21; // Ctrl+U
                std.crypto.secureZero(u8, tail);
                if (!clear_line) return .none;
                self.clear();
            } else self.length += @intCast(n);
        },
    }
    return .edit;
}
