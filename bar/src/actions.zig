const niri = @import("niri");
pub const Session = niri.Actions(niri.SessionCommands{
    .lock = &.{ "md-lock", "-f" },
});
pub const Shortcuts = niri.Actions(struct {
    pub const Command = union(enum) { launcher, power_menu };
    pub fn argv(_: @This(), cmd: Command) []const []const u8 {
        return switch (cmd) {
            .launcher => &.{"md-launch"},
            .power_menu => &.{ "md-bar", "--power" },
        };
    }
}{});
