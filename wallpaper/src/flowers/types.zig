//! What the parts of the flowers preset hand each other. Units are the sketch's own: a cell of the
//! pattern is about 36 across, whatever the screen's resolution.

pub const Point = @Vector(2, f32);

/// The plant's skeleton, before anything is drawn. All of it lives in the arena given to `grow`.
pub const Layout = struct {
    /// Stems, already smoothed.
    vines: []const []const Point = &.{},
    flowers: []const Flower = &.{},
    buds: []const Bud = &.{},
    leaves: []const Leaf = &.{},
    /// Centres of cells nothing grew into, for a loose petal.
    gaps: []const Point = &.{},

    /// `stem` is where the vine enters `cell`, a convex polygon, and `center` its middle.
    pub const Flower = struct { stem: Point, center: Point, cell: []const Point };
    pub const Bud = struct { stem: Point, center: Point };
    /// Grows from the edge `a`-`b` through `center` to `tip`.
    pub const Leaf = struct { a: Point, b: Point, center: Point, tip: Point, cell: []const Point };
};

/// Outlines to paint. Fills are closed; veins are open lines.
pub const Shapes = struct {
    leaves: []const []const Point,
    veins: []const []const Point,
    flowers: []const []const Point,
    /// Over the flowers.
    centers: []const []const Point,
    buds: []const []const Point,
};

pub const Kind = enum { peony, daisy, rose, tulip, bellflower, sunflower, poppy, cosmos, lily, lotus, cornflower, hydrangea, hibiscus, dahlia, pansy, anemone, plumeria, daffodil, iris, lavender, thistle, dandelion, fuchsia, snowdrop };
