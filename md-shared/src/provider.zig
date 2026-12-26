//! Shared NVIDIA NIM chat completions client for md-chat and md-launch.
const std = @import("std");
const Allocator = std.mem.Allocator;

const math_instructions =
    \\For KaTeX math, NEVER use \[ ... \] or \( ... \) delimiters.
    \\Use $ ... $ for inline math, e.g. $A = \pi r^2$.
    \\Use $$ ... $$ for display math, e.g. $$\pi = \frac{C}{d}$$.
    \\In your answer, put each display delimiter on its own line:
    \\$$
    \\\pi = \frac{C}{d}
    \\$$
    \\
    \\
;

pub const system_prompt =
    \\You are answering inside md-chat, a rich desktop Markdown viewer.
    \\Use rich GitHub-Flavored Markdown, tables, images, and concrete runnable
    \\examples when helpful. Always tag fenced code blocks with their language
    \\(e.g. ```zig). Use ```mermaid fences for Mermaid diagrams and ```svg fences
    \\(or inline <svg>) for live vector graphics or CSS/SMIL animations.
    \\
++ math_instructions;

pub const inline_system_prompt =
    \\You are answering inline inside md-launch, a compact rich Markdown panel.
    \\Keep the answer concise and easy to scan, using the same rich features as
    \\md-chat when genuinely helpful: language-tagged code blocks, ```mermaid
    \\diagrams, ```svg graphics/animations, tables, and KaTeX math.
    \\
++ math_instructions;

const chat = @import("chat.zig");
pub const Provider = chat.Provider;
pub const readStream = chat.readStream;
pub const readStreamWithHooks = chat.readStreamWithHooks;

// Both hosts keep this arena alive for the process lifetime.
pub fn load(arena: Allocator, io: std.Io, env: *const std.process.Environ.Map) !Provider {
    var config: Provider = .{};
    if (env.get("HOME")) |home| {
        const path = try std.fs.path.join(arena, &.{ home, ".config", "md-chat", "provider.json" });
        const data = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 * 1024)) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        if (data) |bytes| config = try std.json.parseFromSliceLeaky(Provider, arena, bytes, .{ .ignore_unknown_fields = true });
    }
    if (config.api_key == null and std.mem.eql(u8, config.endpoint, Provider.nim_endpoint))
        config.api_key = env.get("NVIDIA_API_KEY");
    return config;
}
