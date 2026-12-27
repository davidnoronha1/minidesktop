//! What the wallpaper looks like: one of the presets below. main.zig keeps one `Drawing` per screen
//! and calls `draw` when it's time for the next picture.

const Canvas = @import("Canvas.zig");
const Life = @import("Life.zig");
const Flowers = @import("Flowers.zig");

/// Each is also a command line flag, such as `--px 2`. Fields added here become flags too.
pub const Options = struct {
    preset: enum { life, flowers } = .life,
    /// life: pixels per cell, each way.
    px: u16 = 4,
    /// life: generations per second. 0 is every frame of the screen.
    fps: u16 = 30,
    /// The radius in pixels of the hole around the mouse. 0 is none, and ignores the mouse.
    hole: u16 = 120,
    /// flowers: which to grow.
    flower: Flowers.Choice = .mixed,
    /// flowers: the same number grows the same garden. 0 is a new one every time.
    seed: u32 = 0,
    /// A GLSL ES fragment shader to draw with instead, up to `fps` times per second. See Shader.zig.
    shader: ?[:0]const u8 = null,
};

pub const Drawing = struct {
    options: Options = .{},
    life: Life = .{},
    flowers: Flowers = .{},

    /// Set every pixel: they start with whatever an earlier picture left there.
    /// Returns when to draw again, or `.still` to leave it at this one, which then costs nothing.
    pub fn draw(d: *Drawing, canvas: Canvas) !Canvas.Next {
        return switch (d.options.preset) {
            .life => d.life.draw(d.options, canvas),
            .flowers => d.flowers.draw(d.options, canvas),
        };
    }

    pub fn deinit(d: *Drawing) void {
        d.life.deinit();
        d.flowers.deinit();
    }
};
