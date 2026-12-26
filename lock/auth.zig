//! A single unprivileged worker forked before connecting to Wayland. One
//! fixed-size packet per attempt. Only this process calls Linux-PAM.
const std = @import("std");
const linux = std.os.linux;

pub const Secret = [512]u8;
pub var secret: Secret align(4096) = @splat(0);
pub fn clear() void {
    std.crypto.secureZero(u8, &secret);
}

extern fn send(c_int, [*]const u8, usize, c_int) isize;
extern fn recv(c_int, [*]u8, usize, c_int) isize;
extern fn getpwuid(uid: c_uint) ?*const extern struct { name: [*:0]const u8 };
extern fn calloc(usize, usize) ?*anyopaque;
extern fn strdup([*:0]const u8) ?[*:0]u8;
extern fn free(?*anyopaque) void;

// Linux-PAM public application ABI (pam_appl.h).
const Message = extern struct { style: c_int, text: [*:0]const u8 };
const Response = extern struct { text: ?[*:0]u8, code: c_int };
const Conversation = extern struct {
    callback: *const fn (c_int, [*]const *const Message, *[*]Response, *bool) callconv(.c) c_int,
    prompted: *bool,
};
const Handle = opaque {};
extern fn pam_start([*:0]const u8, [*:0]const u8, *const Conversation, *?*Handle) c_int;
extern fn pam_authenticate(*Handle, c_int) c_int;
extern fn pam_end(*Handle, c_int) c_int;

fn converse(count: c_int, messages: [*]const *const Message, result: *[*]Response, prompted: *bool) callconv(.c) c_int {
    const conv_err = 19;
    if (count <= 0 or count > 32) return conv_err;
    const n: usize = @intCast(count);
    var prompt: ?usize = null;
    for (messages[0..n], 0..) |m, i| switch (m.style) {
        1 => { // PAM_PROMPT_ECHO_OFF. Never replay the password as a second factor.
            if (prompted.* or prompt != null) return conv_err;
            prompt = i;
        },
        3, 4 => {}, // PAM_ERROR_MSG, PAM_TEXT_INFO
        else => return conv_err,
    };
    // PAM owns and frees the returned responses on success.
    const responses: [*]Response = @ptrCast(@alignCast(calloc(n, @sizeOf(Response)) orelse return conv_err));
    if (prompt) |i| {
        responses[i].text = strdup(@ptrCast(&secret)) orelse {
            free(responses);
            return conv_err;
        };
        prompted.* = true;
    }
    result.* = responses;
    return 0;
}

fn authenticate(user: [*:0]const u8) bool {
    var prompted = false;
    const conversation = Conversation{ .callback = converse, .prompted = &prompted };
    var handle: ?*Handle = null;
    if (pam_start("login", user, &conversation, &handle) != 0) return false;
    const pam = handle orelse return false;
    const status = pam_authenticate(pam, 1); // PAM_DISALLOW_NULL_AUTHTOK
    return pam_end(pam, status) == 0 and status == 0 and prompted;
}

pub fn packet(fd: c_int, bytes: []const u8) !void {
    if (send(fd, bytes.ptr, bytes.len, linux.MSG.NOSIGNAL) != bytes.len) return error.WorkerDisconnected;
}

pub fn reply(fd: c_int) !u8 {
    var byte: [1]u8 = undefined;
    if (recv(fd, &byte, 1, linux.MSG.TRUNC) != 1) return error.WorkerDisconnected;
    return byte[0];
}

fn protect() !void {
    if (linux.prctl(@backingInt(linux.PR.SET_DUMPABLE), 0, 0, 0, 0) != 0 or
        linux.mlock(&secret, secret.len) != 0) return error.CannotProtectPassword;
}

pub fn silence() !void {
    const null_fd = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
    if (linux.errno(null_fd) != .SUCCESS) return error.NoDevNull;
    defer if (null_fd > 2) {
        _ = linux.close(@intCast(null_fd));
    };
    for (0..3) |i| {
        if (linux.dup2(@intCast(null_fd), @intCast(i)) != i) return error.Dup;
    }
}

fn worker(fd: c_int) !void {
    // Discard inherited compositor, terminal and daemon readiness descriptors.
    if (fd != 3 and linux.dup3(fd, 3, linux.SOCK.CLOEXEC) != 3) return error.Dup;
    if (linux.close_range(4, std.math.maxInt(c_int), .{ .UNSHARE = false, .CLOEXEC = false }) != 0) return error.Close;
    try silence();
    try protect(); // mlock is not inherited across fork
    const account = getpwuid(linux.getuid()) orelse return error.UnknownUser;
    const user = strdup(account.name) orelse return error.OutOfMemory;
    try packet(3, "R");
    while (recv(3, &secret, secret.len, linux.MSG.TRUNC) == secret.len) {
        const ok = secret[0] != 0 and secret[secret.len - 1] == 0 and authenticate(user);
        clear();
        try packet(3, if (ok) "Y" else "N");
        if (ok) return;
    }
}

pub fn pair() ![2]c_int {
    var fds: [2]c_int = undefined;
    if (linux.socketpair(linux.AF.UNIX, linux.SOCK.SEQPACKET | linux.SOCK.CLOEXEC, 0, &fds) != 0) return error.Socket;
    return fds;
}

pub fn start() !c_int {
    if (linux.access("/etc/pam.d/login", 4) != 0) return error.NoLoginPolicy;
    try protect();
    const fds = try pair();
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return error.Fork;
    if (pid == 0) {
        worker(fds[1]) catch linux.exit(1);
        linux.exit(0);
    }
    _ = linux.close(fds[1]);
    if (try reply(fds[0]) != 'R') return error.WorkerNotReady;
    return fds[0];
}
