//! sysinfo for pages: `aerogel.call("sysinfo.<command>", input)` runs a `Command`, and
//! `new aerogel.Channel("sysinfo.<topic>")` follows an `Event`.

const aerogel = @import("aerogel");
const sysinfo = @import("sysinfo.zig");

pub const Capability = struct {
    /// Finds the icons of applications that play sound.
    icons: ?*const aerogel.utils.icons.Icons = null,
    grouping: sysinfo.groups.Policy = .{},
    topics: sysinfo.Topics = .full,
    host: aerogel.CapabilityHost = undefined,
    system: sysinfo.System = undefined,

    pub const Command = sysinfo.Command;

    pub fn start(self: *Capability, host: aerogel.CapabilityHost) !void {
        self.host = host;
        self.system = .startSelected(host.allocator, host.io, host.loop, .{ .ctx = self, .on_event = publish, .grouping = self.grouping }, self.icons, self.topics);
    }

    pub fn stop(self: *Capability) void {
        self.system.stop();
    }

    pub fn run(self: *Capability, command: Command) !void {
        if (command == .watch) return self.system.watch(self.topics.intersectWith(.initMany(command.watch)));
        try self.system.run(command);
    }

    fn publish(ctx: ?*anyopaque, event: sysinfo.Event) void {
        const self: *Capability = @ptrCast(@alignCast(ctx.?));
        if (!self.topics.contains(@as(sysinfo.Topic, event))) return;
        switch (event) {
            inline else => |value, topic| self.host.publish(@tagName(topic), value),
        }
    }
};
