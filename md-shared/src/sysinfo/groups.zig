//! Group processes into applications, so a browser with thirty processes is one row.
//!
//! A process belongs to its topmost ancestor below a "launcher": the compositor, a shell, a
//! terminal, a service supervisor. Everything an app starts then counts as the app, while two
//! things started from one terminal stay apart. Groups with the same name are merged.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Proc = struct { pid: u32, ppid: u32, comm: []const u8, cmdline: []const u8 };
pub const Usage = struct { cpu: f64 = 0, mem: u64 = 0, vram: u64 = 0 };
pub const Group = struct { name: []const u8, count: u32 = 0, usage: Usage = .{} };

const launchers = [_][]const u8{
    "init",    "runit",   "runsvdir",     "runsv",            "systemd",       "openrc",
    "login",   "agetty",  "greetd",       "sddm",             "sddm-helper",   "gdm",
    "elogind", "niri",    "niri-session", "dbus-run-session", "turnstiled",    "sh",
    "bash",    "zsh",     "fish",         "dash",             "nu",            "tmux",
    "screen",  "sudo",    "doas",         "su",               "foot",          "alacritty",
    "kitty",   "wezterm", "ghostty",      "xterm",            "gnome-session", "fuzzel",
    "timeout", "env",     "nohup",        "setsid",
};

/// Programs whose first argument says more than their own name.
const interpreters = [_][]const u8{ "python", "python3", "node", "bun", "ruby", "perl", "java" };

fn isOneOf(name: []const u8, list: []const []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, name, item)) return true;
    }
    return false;
}

/// The program's own name: argv[0] without its directory, falling back to the kernel's name.
fn program(p: Proc) []const u8 {
    var args = std.mem.splitScalar(u8, p.cmdline, 0);
    var first = args.first();
    // Some programs (Chromium) rewrite their command line into one space separated string.
    if (std.mem.indexOfScalar(u8, first, ' ')) |space| first = first[0..space];
    // A login shell is "-bash"; a process title can end in ":".
    const base = std.mem.trim(u8, std.fs.path.basename(first), "-: ");
    if (base.len == 0) return p.comm;
    // Executables like ".../versions/2.1.0" say nothing; the kernel's name may.
    return if (std.ascii.isDigit(base[0])) p.comm else base;
}

/// The name shown for a group whose top process is `p`.
pub fn displayName(arena: Allocator, p: Proc) ![]const u8 {
    const name = program(p);
    if (std.mem.startsWith(u8, name, "chrom")) return "Chromium";
    if (std.mem.startsWith(u8, name, "firefox")) return "Firefox";
    // Zig's build runner.
    if (std.mem.eql(u8, name, "maker")) return "zig";
    if (std.mem.startsWith(u8, name, "pipewire") or std.mem.eql(u8, name, "wireplumber")) return "PipeWire";
    if (!isOneOf(name, &interpreters)) return name;

    var args = std.mem.tokenizeScalar(u8, p.cmdline, 0);
    _ = args.next();
    while (args.next()) |arg| {
        if (arg[0] == '-') continue;
        return std.fmt.allocPrint(arena, "{s} {s}", .{ name, std.fs.path.basename(arg) });
    }
    return name;
}

pub const Policy = struct {
    extra_launchers: []const []const u8 = &.{},
    label: ?*const fn (Proc, []const u8) ?[]const u8 = null,
};

fn isLauncher(p: Proc, policy: Policy) bool {
    if (isOneOf(program(p), policy.extra_launchers) or isOneOf(p.comm, policy.extra_launchers)) return true;
    return isOneOf(program(p), &launchers) or isOneOf(p.comm, &launchers);
}

/// `usage[i]` belongs to `procs[i]`. Everything returned lives in `arena`.
pub fn group(arena: Allocator, procs: []const Proc, usage: []const Usage, policy: Policy) ![]Group {
    var by_pid: std.AutoHashMapUnmanaged(u32, usize) = .empty;
    for (procs, 0..) |p, i| try by_pid.put(arena, p.pid, i);

    var groups: std.StringArrayHashMapUnmanaged(Group) = .empty;
    for (procs, 0..) |p, i| {
        var top = p;
        if (!isLauncher(p, policy)) {
            // The step limit guards against a parent cycle from pids reused mid-scan.
            var steps: u32 = 0;
            while (steps < 64 and top.ppid > 1) : (steps += 1) {
                const parent = procs[by_pid.get(top.ppid) orelse break];
                if (isLauncher(parent, policy)) break;
                top = parent;
            }
        }
        // Kernel threads are pid 2 and its children.
        const custom = if (policy.label) |label| label(top, program(top)) else null;
        const name = if (top.pid == 2 or top.ppid == 2) "Kernel" else custom orelse try displayName(arena, top);
        const entry = try groups.getOrPutValue(arena, name, .{ .name = name });
        const g = entry.value_ptr;
        g.count += 1;
        g.usage.cpu += usage[i].cpu;
        g.usage.mem += usage[i].mem;
        g.usage.vram += usage[i].vram;
    }
    return groups.values();
}
