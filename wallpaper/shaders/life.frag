#version 310 es // for textureGather
// Conway's Game of Life: md-wallpaper's `--preset life`. The cells are read back from the last picture.
precision highp float;

uniform float time;
uniform int frame;
uniform vec2 resolution;
uniform vec2 pointer;
uniform float hole;
uniform sampler2D previous;
out vec4 color;

const int px = 4; // pixels per cell
const float fade = 6.0 / 255.0; // how much of its trail a dead cell loses per generation
const int patch_every = 15; // generations until random cells land somewhere
const int patch_size = 12;

const vec3 background = vec3(0x11, 0x11, 0x1b) / 255.0;
const vec3 trail = vec3(0x45, 0x37, 0x5e) / 255.0;
const vec3 live = vec3(0xcb, 0xa6, 0xf7) / 255.0;

// The usual hash for shaders, which have no random numbers: from 0 to 1, different for every `at` and time.
float random(vec2 at) {
    return fract(sin(dot(at, vec2(12.9898, 78.233)) + fract(time) * 100.0) * 43758.5453);
}

// Which of the four cells that meet at a corner are alive, 1 or 0 each.
//
// Reading the eight neighbours one by one takes eight texture reads. textureGather returns four
// pixels for about the price of one: those around a point, here the corner where four cells touch,
// so one pixel of each. It gives them in this order, with y going up as everywhere in OpenGL:
//
//      x | y
//     ---+---
//      w | z
//
// Past an edge of the screen it goes on at the opposite one, because textures repeat by default.
vec4 corner(float x, float y) {
    const int green = 1; // the channel that tells a live cell from a trail
    return step(0.5, textureGather(previous, vec2(x, y) / resolution, green));
}

void main() {
    ivec2 grid = (ivec2(resolution) + px - 1) / px;
    ivec2 cell = ivec2(gl_FragCoord.xy) / px;

    // This cell is E, and its neighbours are the others:
    //
    //      A | B | C
    //     ---+---+--- high.y     The corner at low, low has D E H G,
    //      D | E | F             and the one at high, high has B C F E.
    //     ---+---+--- low.y      That is all but A and I, with E twice.
    //      G | H | I
    //      low.x high.x
    vec2 low = vec2(cell * px);
    vec2 high = min(low + float(px), resolution); // the last cell may be cut off
    float a = corner(low.x, high.y).x;
    float i = corner(high.x, low.y).z;
    float around = dot(corner(low.x, low.y) + corner(high.x, high.y), vec4(1)) + a + i; // dot adds all four up

    vec3 was = texelFetch(previous, cell * px, 0).rgb;
    bool alive = was.g > 0.5;
    if (alive) around -= 2.0; // E itself

    // The same place for every pixel, since only the time changes it.
    ivec2 patch_at = ivec2(vec2(random(vec2(1)), random(vec2(2))) * vec2(grid));
    ivec2 in_patch = cell - patch_at;
    bool scatter = frame == 0 || (frame % patch_every == 0 && min(in_patch.x, in_patch.y) >= 0 && max(in_patch.x, in_patch.y) < patch_size);

    if ((scatter && random(vec2(cell)) < 0.5) || around == 3.0 || (alive && around == 2.0)) {
        color = vec4(live, 1);
    } else {
        // How bright its trail is, read back from its colour: 1 when it has just died, 0 when gone.
        float left = alive ? 1.0 : (was.b - background.b) / (trail.b - background.b);
        color = vec4(mix(background, trail, max(left - fade, 0.0)), 1);
    }

    // Around the mouse cells die by chance: always at the middle, hardly ever at the edge, so that
    // no circle shows. Now and then one is born near the edge, so that Life stays to grow back.
    float away = distance((vec2(cell) + 0.5) * float(px), pointer) / max(hole, 1.0);
    if (pointer.x >= 0.0 && away < 1.0) {
        float chance = random(vec2(cell) + 0.5);
        if (away > 0.7 && chance > 0.98) {
            color.rgb = live;
        } else if (color.g > 0.5 && chance > smoothstep(0.4, 1.0, away)) {
            color.rgb = mix(background, trail, 0.5);
        }
    }
}
