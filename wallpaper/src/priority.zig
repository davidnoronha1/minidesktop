//! Runs the program only on CPU time that nothing else wants.

const std = @import("std");
const linux = std.os.linux;

/// Returns in a child process with the lowest priority there is. The original process waits for it
/// and exits the same way; when it is killed, so is the child.
///
/// SCHED_IDLE alone is not enough: with autogroups the kernel first divides the CPU between
/// sessions, and only then within one. So the child gets a session of its own, at nice 19. The
/// original stays in the terminal's session, for Ctrl+C.
pub fn drop() void {
    const parent = linux.getpid();
    const child = linux.fork();
    if (linux.errno(child) != .SUCCESS) return idle();
    if (child != 0) wait(@intCast(child));

    _ = linux.prctl(@backingInt(linux.PR.SET_PDEATHSIG), @backingInt(linux.SIG.TERM), 0, 0, 0);
    // It may have died before that.
    if (linux.getppid() != parent) linux.exit(1);
    _ = linux.setsid();
    // Missing without autogroups, which is fine.
    const file = linux.open("/proc/self/autogroup", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    if (linux.errno(file) == .SUCCESS) {
        _ = linux.write(@intCast(file), "19", 2);
        _ = linux.close(@intCast(file));
    }
    idle();
}

fn idle() void {
    _ = linux.sched_setscheduler(0, .{ .mode = .IDLE }, &.{ .priority = 0 });
}

fn wait(child: linux.pid_t) noreturn {
    var status: i32 = 0;
    while (linux.errno(linux.waitpid(child, &status, 0)) == .INTR) {}
    linux.exit(if (linux.W.IFEXITED(@bitCast(status))) linux.W.EXITSTATUS(@bitCast(status)) else 1);
}
