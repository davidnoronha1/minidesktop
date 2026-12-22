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
    // md-bar's own processes, and the aerogel browser it shares with the other tools.
    if (std.mem.startsWith(u8, name, "md-") or std.mem.startsWith(u8, name, "aerogel") or
        std.mem.startsWith(u8, name, "daemon-browser") or
        std.mem.indexOf(u8, p.cmdline, "/aerogel/daemon-browser") != null) return "minidesktop";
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

fn isLauncher(p: Proc) bool {
    return isOneOf(program(p), &launchers) or isOneOf(p.comm, &launchers);
}

/// `usage[i]` belongs to `procs[i]`. Everything returned lives in `arena`.
pub fn group(arena: Allocator, procs: []const Proc, usage: []const Usage) ![]Group {
    var by_pid: std.AutoHashMapUnmanaged(u32, usize) = .empty;
    for (procs, 0..) |p, i| try by_pid.put(arena, p.pid, i);

    var groups: std.StringArrayHashMapUnmanaged(Group) = .empty;
    for (procs, 0..) |p, i| {
        var top = p;
        if (!isLauncher(p)) {
            // The step limit guards against a parent cycle from pids reused mid-scan.
            var steps: u32 = 0;
            while (steps < 64 and top.ppid > 1) : (steps += 1) {
                const parent = procs[by_pid.get(top.ppid) orelse break];
                if (isLauncher(parent)) break;
                top = parent;
            }
        }
        // Kernel threads are pid 2 and its children.
        const name = if (top.pid == 2 or top.ppid == 2) "Kernel" else try displayName(arena, top);
        const entry = try groups.getOrPutValue(arena, name, .{ .name = name });
        const g = entry.value_ptr;
        g.count += 1;
        g.usage.cpu += usage[i].cpu;
        g.usage.mem += usage[i].mem;
        g.usage.vram += usage[i].vram;
    }
    return groups.values();
}

test "group follows parents up to a launcher and merges equal names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const procs = [_]Proc{
        .{ .pid = 1, .ppid = 0, .comm = "runit", .cmdline = "runit" },
        .{ .pid = 2, .ppid = 0, .comm = "kthreadd", .cmdline = "" },
        .{ .pid = 3, .ppid = 2, .comm = "kworker", .cmdline = "" },
        .{ .pid = 10, .ppid = 1, .comm = "niri", .cmdline = "niri\x00--session" },
        .{ .pid = 20, .ppid = 10, .comm = "chromium", .cmdline = "/usr/lib/chromium/chromium\x00" },
        .{ .pid = 21, .ppid = 20, .comm = "chromium", .cmdline = "/usr/lib/chromium/chromium --type=zygote" },
        .{ .pid = 22, .ppid = 21, .comm = "chromium", .cmdline = "/usr/lib/chromium/chromium --type=renderer" },
        .{ .pid = 30, .ppid = 10, .comm = "foot", .cmdline = "foot" },
        .{ .pid = 31, .ppid = 30, .comm = "bash", .cmdline = "-bash" },
        .{ .pid = 32, .ppid = 31, .comm = "python3", .cmdline = "/usr/bin/python3\x00-I\x00/tmp/x.py" },
        .{ .pid = 40, .ppid = 1, .comm = "daemon-browser", .cmdline = "daemon-browser --type=gpu" },
    };
    var usage: [procs.len]Usage = @splat(.{ .mem = 1 });
    usage[22 - 16].cpu = 5; // the renderer
    const list = try group(arena.allocator(), &procs, &usage);

    const find = struct {
        fn f(l: []const Group, name: []const u8) Group {
            for (l) |g| if (std.mem.eql(u8, g.name, name)) return g;
            unreachable;
        }
    }.f;
    try std.testing.expectEqual(@as(u32, 3), find(list, "Chromium").count);
    try std.testing.expectEqual(@as(f64, 5), find(list, "Chromium").usage.cpu);
    try std.testing.expectEqual(@as(u32, 2), find(list, "Kernel").count);
    try std.testing.expectEqual(@as(u32, 1), find(list, "python3 x.py").count);
    try std.testing.expectEqual(@as(u32, 1), find(list, "bash").count);
    try std.testing.expectEqual(@as(u32, 1), find(list, "minidesktop").count);
}
