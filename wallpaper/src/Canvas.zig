//! The pixels of one screen, at its real resolution, in memory shared with the compositor.

/// 0xRRGGBB each, row by row from the top left. Each row starts `stride` after the last.
pixels: []u32,
width: u32,
height: u32,
stride: u32,
/// Since the program started.
seconds: f64,
/// Where the mouse is, in pixels, while it is over the wallpaper.
pointer: ?[2]f32 = null,
/// How many pictures ago `pixels` was drawn, and still has. 0 is never.
age: u64 = 0,
/// What differs from the last picture, as left, top, right and bottom. Everything unless it's set.
changed: ?*[4]u32 = null,

const Canvas = @This();

pub const Next = union(enum) {
    /// Never, unless the screen changes.
    still,
    /// This many seconds after the start of this picture; 0 is every frame of the screen. Later
    /// while nobody can see it.
    after: f64,
};

pub fn row(canvas: Canvas, y: usize) []u32 {
    return canvas.pixels[y * canvas.stride ..][0..canvas.width];
}
