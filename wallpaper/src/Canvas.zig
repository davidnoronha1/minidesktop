//! The pixels of one screen, at its real resolution, in memory shared with the compositor.

/// 0xRRGGBB each, row by row from the top left.
pixels: []u32,
width: u32,
height: u32,
/// Since the program started.
seconds: f64,

const Canvas = @This();

pub const Next = union(enum) {
    /// Never, unless the screen changes.
    still,
    /// This many seconds after the start of this picture; 0 is every frame of the screen. Later
    /// while nobody can see it.
    after: f64,
};

pub fn row(canvas: Canvas, y: usize) []u32 {
    return canvas.pixels[y * canvas.width ..][0..canvas.width];
}
