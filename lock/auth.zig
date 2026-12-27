//! Unprivileged reauthentication of the real UID. Only the child calls
//! Linux-PAM. The native host sends one fixed-size record per attempt.
const std = @import("std");
const linux = std.os.linux;

pub const Secret = [512]u8;
extern fn send(c_int, [*]const u8, usize, c_int) isize;
extern fn recv(c_int, [*]u8, usize, c_int) isize;
extern fn getpwuid(uid: c_uint) ?*const extern struct { name: [*:0]const u8 };
extern fn calloc(usize, usize) ?*anyopaque;
extern fn strdup([*:0]const u8) ?[*:0]u8;
extern fn free(?*anyopaque) void;

// Linux-PAM public application ABI (pam_appl.h).
const Message = extern struct { style: c_int, text: [*:0]const u8 };
const Response = extern struct { text: ?[*:0]u8, code: c_int };
const Prompt = struct {
    secret: *const Secret,
    answered: bool = false,
};
const Conversation = extern struct {
    callback: *const fn (c_int, [*]const *const Message, *[*]Response, *Prompt) callconv(.c) c_int,
    data: *Prompt,
};
const Handle = opaque {};
extern fn pam_start([*:0]const u8, [*:0]const u8, *const Conversation, *?*Handle) c_int;
extern fn pam_authenticate(*Handle, c_int) c_int;
extern fn pam_end(*Handle, c_int) c_int;

fn converse(count: c_int, messages: [*]const *const Message, result: *[*]Response, data: *Prompt) callconv(.c) c_int {
    const conv_err = 19;
    if (count <= 0 or count > 32) return conv_err;
    const n: usize = @intCast(count);
    var prompt: ?usize = null;
    for (messages[0..n], 0..) |m, i| switch (m.style) {
        1 => { // PAM_PROMPT_ECHO_OFF. Never replay the password as a second factor.
            if (data.answered or prompt != null) return conv_err;
            prompt = i;
        },
        3, 4 => {}, // PAM_ERROR_MSG, PAM_TEXT_INFO
        else => return conv_err,
    };
    // PAM owns and frees the returned responses on success.
    const responses: [*]Response = @ptrCast(@alignCast(calloc(n, @sizeOf(Response)) orelse return conv_err));
    if (prompt) |i| {
        responses[i].text = strdup(@ptrCast(data.secret)) orelse {
            free(responses);
            return conv_err;
        };
        data.answered = true;
    }
    result.* = responses;
    return 0;
}

fn authenticate(user: [*:0]const u8, secret: *const Secret) bool {
    var prompt = Prompt{ .secret = secret };
    const conversation = Conversation{ .callback = converse, .data = &prompt };
    var handle: ?*Handle = null;
    if (pam_start("login", user, &conversation, &handle) != 0) return false;
    const pam = handle orelse return false;
    const status = pam_authenticate(pam, 1); // PAM_DISALLOW_NULL_AUTHTOK
    return pam_end(pam, status) == 0 and status == 0 and prompt.answered;
}

fn packet(fd: c_int, bytes: []const u8) !void {
    if (send(fd, bytes.ptr, bytes.len, linux.MSG.NOSIGNAL) != bytes.len) return error.WorkerDisconnected;
}

fn reply(fd: c_int) !u8 {
    var byte: [1]u8 = undefined;
    if (recv(fd, &byte, 1, linux.MSG.TRUNC) != 1) return error.WorkerDisconnected;
    return byte[0];
}

fn protect(buffer: *Secret) !void {
    if (linux.prctl(@backingInt(linux.PR.SET_DUMPABLE), 0, 0, 0, 0) != 0 or
        linux.mlock(buffer, buffer.len) != 0) return error.CannotProtectPassword;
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

fn worker(fd: c_int, secret: *Secret) !void {
    // Discard inherited compositor, terminal and daemon readiness descriptors.
    if (fd != 3 and linux.dup3(fd, 3, linux.SOCK.CLOEXEC) != 3) return error.Dup;
    if (linux.close_range(4, std.math.maxInt(c_int), .{ .UNSHARE = false, .CLOEXEC = false }) != 0) return error.Close;
    try silence();
    try protect(secret); // mlock is not inherited across fork
    const account = getpwuid(linux.getuid()) orelse return error.UnknownUser;
    const user = strdup(account.name) orelse return error.OutOfMemory;
    try packet(3, "R");
    while (recv(3, secret, secret.len, linux.MSG.TRUNC) == secret.len) {
        const ok = secret[0] != 0 and secret[secret.len - 1] == 0 and authenticate(user, secret);
        std.crypto.secureZero(u8, secret);
        try packet(3, if (ok) "Y" else "N");
        if (ok) return;
    }
}

fn pair() ![2]c_int {
    var fds: [2]c_int = undefined;
    if (linux.socketpair(linux.AF.UNIX, linux.SOCK.SEQPACKET | linux.SOCK.CLOEXEC, 0, &fds) != 0) return error.Socket;
    return fds;
}

/// Start before creating threads. Each instance owns a locked page and a
/// private socket to a single child. Never pass either to an untrusted client.
pub const Worker = struct {
    fd: c_int,
    pid: linux.pid_t,
    secret: *Secret,
    pending: bool = false,

    pub fn start() !Worker {
        if (linux.access("/etc/pam.d/login", 4) != 0) return error.NoLoginPolicy;
        const buffer = try std.heap.page_allocator.create(Secret);
        errdefer std.heap.page_allocator.destroy(buffer);
        buffer.* = @splat(0);
        try protect(buffer);
        const fds = try pair();

        const pid = linux.fork();
        if (pid == 0) {
            worker(fds[1], buffer) catch linux.exit(1);
            linux.exit(0);
        }
        _ = linux.close(fds[1]);
        errdefer {
            _ = linux.close(fds[0]);
            if (linux.errno(pid) == .SUCCESS) reap(@intCast(pid));
        }
        if (linux.errno(pid) != .SUCCESS) return error.Fork;
        if (try reply(fds[0]) != 'R') return error.WorkerNotReady;
        return .{ .fd = fds[0], .pid = @intCast(pid), .secret = buffer };
    }

    /// Submit a NUL-terminated password in the locked input buffer. Wipe
    /// the buffer even if the worker has disconnected.
    pub fn submit(self: *Worker) !void {
        defer std.crypto.secureZero(u8, self.secret);
        if (self.pending) return error.Busy;
        if (self.secret[0] == 0 or self.secret[self.secret.len - 1] != 0) return error.InvalidPassword;
        try packet(self.fd, self.secret);
        self.pending = true;
    }

    /// Call on readability. EOF, malformed and unsolicited replies fail closed.
    pub fn result(self: *Worker) !bool {
        if (!self.pending) return error.UnexpectedReply;
        self.pending = false;
        return switch (try reply(self.fd)) {
            'Y' => true,
            'N' => false,
            else => error.UnexpectedReply,
        };
    }

    fn reap(pid: linux.pid_t) void {
        var status: i32 = undefined;
        while (linux.errno(linux.waitpid(pid, &status, 0)) == .INTR) {}
    }

    pub fn deinit(self: *Worker) void {
        std.crypto.secureZero(u8, self.secret);
        std.heap.page_allocator.destroy(self.secret);
        _ = linux.close(self.fd);
        reap(self.pid);
        self.* = undefined;
    }
};

test "submit clears the input even on error and only a pending attempt accepts a reply" {
    const fds = try pair();
    defer _ = linux.close(fds[0]);
    defer _ = linux.close(fds[1]);
    var buffer: Secret = @splat(0);
    var client: Worker = .{ .secret = &buffer, .fd = fds[0], .pid = 0 };
    try std.testing.expectError(error.UnexpectedReply, client.result());
    try std.testing.expectError(error.InvalidPassword, client.submit());
    @memcpy(buffer[0..4], "test");
    try client.submit();
    try std.testing.expect(std.mem.allEqual(u8, &buffer, 0));
    buffer[0] = 42;
    try std.testing.expectError(error.Busy, client.submit());
    try std.testing.expect(std.mem.allEqual(u8, &buffer, 0));
    try packet(fds[1], "Y!");
    try std.testing.expectError(error.WorkerDisconnected, client.result());
}

test "conversation refuses visible and repeated prompts" {
    const buffer: Secret = @splat(0);
    var data = Prompt{ .secret = &buffer };
    const hidden = Message{ .style = 1, .text = "password" };
    const visible = Message{ .style = 2, .text = "name" };
    var result: [*]Response = undefined;
    try std.testing.expect(converse(1, &.{&visible}, &result, &data) != 0);
    try std.testing.expect(converse(2, &.{ &hidden, &hidden }, &result, &data) != 0);
    data.answered = true;
    try std.testing.expect(converse(1, &.{&hidden}, &result, &data) != 0);
}
