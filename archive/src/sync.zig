const std = @import("std");

const c = @import("c");

pub const Mutex = struct {
    inner: c.pthread_mutex_t = std.mem.zeroes(c.pthread_mutex_t),

    pub fn init(self: *Mutex) void {
        _ = c.pthread_mutex_init(&self.inner, null);
    }

    pub fn deinit(self: *Mutex) void {
        _ = c.pthread_mutex_destroy(&self.inner);
    }

    pub fn lock(self: *Mutex) void {
        _ = c.pthread_mutex_lock(&self.inner);
    }

    pub fn unlock(self: *Mutex) void {
        _ = c.pthread_mutex_unlock(&self.inner);
    }
};

pub const Cond = struct {
    inner: c.pthread_cond_t = std.mem.zeroes(c.pthread_cond_t),

    pub fn init(self: *Cond) void {
        _ = c.pthread_cond_init(&self.inner, null);
    }

    pub fn deinit(self: *Cond) void {
        _ = c.pthread_cond_destroy(&self.inner);
    }

    pub fn wait(self: *Cond, mu: *Mutex) void {
        _ = c.pthread_cond_wait(&self.inner, &mu.inner);
    }

    /// Returns true if timed out, false if signalled.
    pub fn timedWaitMs(self: *Cond, mu: *Mutex, timeout_ms: u64) bool {
        var ts: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_REALTIME, &ts);
        const add_sec: i64 = @intCast(timeout_ms / 1000);
        const add_ns: i64 = @intCast((timeout_ms % 1000) * 1_000_000);
        ts.tv_sec += add_sec;
        ts.tv_nsec += add_ns;
        if (ts.tv_nsec >= 1_000_000_000) {
            ts.tv_sec += 1;
            ts.tv_nsec -= 1_000_000_000;
        }
        const rc = c.pthread_cond_timedwait(&self.inner, &mu.inner, &ts);
        return rc == c.ETIMEDOUT;
    }

    pub fn signal(self: *Cond) void {
        _ = c.pthread_cond_signal(&self.inner);
    }

    pub fn broadcast(self: *Cond) void {
        _ = c.pthread_cond_broadcast(&self.inner);
    }
};

pub fn monotonicMs() i64 {
    var ts: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &ts);
    return @as(i64, ts.tv_sec) * 1000 + @divTrunc(@as(i64, ts.tv_nsec), 1_000_000);
}
