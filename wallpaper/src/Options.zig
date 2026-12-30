//! Each field is also a command line flag, such as `--seed 7`, and is saved in a `.wall` file. Fields
//! added here become both.

const Flowers = @import("Flowers.zig");

/// life is shaders/life.frag, on the GPU. flowers needs no GPU.
preset: enum { life, flowers } = .life,
/// Shaders, life too: pictures per second at most. 0 is every frame of the screen.
fps: u16 = 30,
/// The radius in pixels of the hole around the mouse. 0 is none, and ignores the mouse. Only with --live.
hole: u16 = 60,
/// flowers: which to grow.
flower: Flowers.Choice = .mixed,
/// flowers: how far apart they are, in percent. They stay the same size. 100 is close together.
spacing: u16 = 135,
/// flowers: the same number grows the same garden. 0 is a new one every time.
seed: u32 = 0,
