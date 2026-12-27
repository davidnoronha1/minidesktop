#version 300 es
// Conway's Game of Life, like md-wallpaper's own. The cells are read back from the last picture.
precision highp float;

uniform float time;
uniform int frame;
uniform vec2 resolution;
uniform sampler2D previous;
out vec4 color;

const int px = 4; // pixels per cell
const float fade = 6.0 / 255.0; // how much of its trail a dead cell loses per generation
const int patch_every = 15; // generations until random cells land somewhere
const int patch_size = 12;

const vec3 background = vec3(0x11, 0x11, 0x1b) / 255.0;
const vec3 trail = vec3(0x45, 0x37, 0x5e) / 255.0;
const vec3 live = vec3(0xcb, 0xa6, 0xf7) / 255.0;

float random(vec2 at) {
    return fract(sin(dot(at, vec2(12.9898, 78.233)) + fract(time) * 100.0) * 43758.5453);
}

void main() {
    ivec2 grid = (ivec2(resolution) + px - 1) / px;
    ivec2 cell = ivec2(gl_FragCoord.xy) / px;

    int around = 0;
    vec3 was;
    bool alive;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        vec3 it = texelFetch(previous, (cell + ivec2(x, y) + grid) % grid * px, 0).rgb;
        bool lives = it.g > 0.5;
        if (x == 0 && y == 0) { was = it; alive = lives; }
        else around += int(lives);
    }

    ivec2 patch_at = ivec2(vec2(random(vec2(1)), random(vec2(2))) * vec2(grid));
    ivec2 in_patch = cell - patch_at;
    bool scatter = frame == 0 || (frame % patch_every == 0 && min(in_patch.x, in_patch.y) >= 0 && max(in_patch.x, in_patch.y) < patch_size);

    if ((scatter && random(vec2(cell)) < 0.5) || around == 3 || (alive && around == 2)) {
        color = vec4(live, 1);
    } else {
        float left = alive ? 1.0 : (was.b - background.b) / (trail.b - background.b);
        color = vec4(mix(background, trail, max(left - fade, 0.0)), 1);
    }
}
