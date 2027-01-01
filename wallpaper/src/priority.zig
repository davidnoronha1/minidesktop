//! Runs the program only on CPU time that nothing else wants, once it shows its first picture. Before
//! that it would keep someone waiting, for seconds while the computer is busy.

const linux = @import("std").os.linux;

/// SCHED_IDLE alone is not enough: with autogroups the kernel first divides the CPU between
/// sessions, and only then within one. So this leaves the terminal for a session of its own, at
/// nice 19. Ctrl+C no longer reaches it: `make stop` ends it.
pub fn leaveSession() void {
    if (linux.errno(linux.setsid()) != .SUCCESS and linux.getsid(0) != linux.getpid()) {
        // The leader of a process group, such as a shell's job, can't leave. A child can.
        const child = linux.fork();
        if (linux.errno(child) == .SUCCESS) {
            if (child != 0) linux.exit(0);
            _ = linux.setsid();
        }
    }
}

pub fn drop() void {
    // Only in a session of our own: this is for all of it. Missing without autogroups.
    if (linux.getsid(0) == linux.getpid()) {
        const file = linux.open("/proc/self/autogroup", .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        if (linux.errno(file) == .SUCCESS) {
            _ = linux.write(@intCast(file), "19", 2);
            _ = linux.close(@intCast(file));
        }
    }
    _ = linux.sched_setscheduler(0, .{ .mode = .IDLE }, &.{ .priority = 0 });
}
