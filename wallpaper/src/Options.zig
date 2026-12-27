//! Each field is also a command line flag, such as `--seed 7`. Fields added here become flags too.

const Flowers = @import("Flowers.zig");

/// life is shaders/life.frag, on the GPU. flowers needs no GPU.
preset: enum { life, flowers } = .life,
/// A GLSL ES fragment shader of your own to draw with instead. See Shader.zig.
shader: ?[:0]const u8 = null,
/// Shaders, life too: pictures per second at most. 0 is every frame of the screen.
fps: u16 = 30,
/// The radius in pixels of the hole around the mouse. 0 is none, and ignores the mouse.
hole: u16 = 60,
/// flowers: which to grow.
flower: Flowers.Choice = .mixed,
/// flowers: how far apart they are, in percent. They stay the same size. 100 is close together.
spacing: u16 = 135,
/// flowers: the same number grows the same garden. 0 is a new one every time.
seed: u32 = 0,
