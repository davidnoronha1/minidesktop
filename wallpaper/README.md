# md-wallpaper

Conway's Game of Life or a garden of flowers as the desktop wallpaper, or a GLSL shader of your own.
Life is a shader too, and runs on the GPU. Flowers is drawn on the CPU by one static binary with no
libraries.

```sh
make run        # over the current wallpaper, in the background; STATS=1 prints what it costs
make stop       # back to the wallpaper you had
make run FPS=60         # generations per second (0: every frame)
make run PRESET=flowers # a new garden every time; SEED=7 for the same one
make run PRESET=flowers FLOWER=tulip
make run PRESET=flowers SPACING=180 # percent; 135 if left out, 100 for close together
make run SHADER_FILE=my.frag
make run HOLE=60        # a smaller hole around the mouse; HOLE=0 for none
make install    # to ~/.local/bin
make test       # flowers, at odd sizes and with the mouse
make watch      # compile errors as you save
```

Needs a compositor with `wlr-layer-shell` and `viewporter`, such as niri or sway. To start it with
niri, replace `swaybg` in `config.kdl` with
`spawn-at-startup "md-wallpaper"`, plus `"--preset" "flowers"` for
the garden.

## The mouse

Over the wallpaper itself, the mouse makes a hole of `--hole` pixels in radius. When it moves on, vines
creep back in from where they were cut and flowers open on them, or Life spreads in from the rim.
Flowers repaints only what changes, about 4 ms per picture at 1080p, and is still again soon after.
`--hole 0` turns it off, and then flowers keeps nothing in memory.

## Flowers

`--preset flowers` fills the screen with vines, leaves and 24 kinds of flowers. `--flower` grows only
one: peony, daisy, rose, tulip, bellflower, sunflower, poppy, cosmos, lily, lotus, cornflower, hydrangea,
hibiscus, dahlia, pansy, anemone, plumeria, daffodil, iris, lavender, thistle, dandelion, fuchsia or
snowdrop. The colors are pastels, at the top of [Flowers.zig](src/Flowers.zig). It is a still picture:
about 0.07 s to draw at 1080p, then nothing. The vines and the first three flowers are from Lingdong
Huang's sketch [ornalt](https://github.com/LingDong-/dither-sketches/blob/main/ornalt.dh).

## Shaders

`md-wallpaper --shader file.frag` draws with a GLSL ES fragment shader, up to `--fps` times a second:

```glsl
#version 300 es
precision highp float;
uniform float time;             // seconds since the start
uniform int frame;              // pictures drawn before this one
uniform vec2 resolution;        // of the screen, in pixels
uniform vec2 pointer;           // the mouse, in pixels, or negative while it is elsewhere
uniform float hole;             // the radius to keep clear around it, in pixels, from --hole
uniform sampler2D previous;     // the last picture, black in frame 0
out vec4 color;

void main() { color = vec4(gl_FragCoord.xy / resolution, 0.5 + 0.5 * sin(time), 1); }
```

Declare only the uniforms you use: without `time`, `frame` and `previous` it is
drawn once, or when the mouse moves if it uses `pointer`.
[shaders/life.frag](shaders/life.frag) is Life, which reads its cells back from `previous`. Its rule,
colours and cell size are at the top, and it is built into the program, so `make` again after a change.

Life and other shaders run in a second program, `md-wallpaper-shader`, because it needs the graphics driver, which takes
about 40 MB of memory on NVIDIA, and 90 MB the first time it compiles a shader. `make` builds it if the headers of EGL, OpenGL ES and GBM are
installed (on Void `libglvnd-devel` and `libgbm-devel`). It draws on the GPU the compositor uses, with
`linux-dmabuf` version 4. [src/Shader.zig](src/Shader.zig) is all of the OpenGL.

## Changing it

- [shaders/life.frag](shaders/life.frag): Life.
- [src/Options.zig](src/Options.zig): the options, each a command line flag.
- [src/Flowers.zig](src/Flowers.zig): the colours, and how much fits on a screen.
  [layout.zig](src/flowers/layout.zig) grows the vines, [shapes.zig](src/flowers/shapes.zig) has a
  function per flower, and [paint.zig](src/flowers/paint.zig) fills and strokes outlines.
- [src/main.zig](src/main.zig): screens, buffers and timing. It shares its Wayland code with
  `md-layer-proxy`, as aerogel's `wayland` module.

## What it costs

Measured on one 1920x1080 144 Hz laptop screen with an NVIDIA RTX 3050 Ti, in percent of one CPU core:

| Life | md-wallpaper | niri |
|---|---|---|
| 4 px cells, 30 pictures/s (default) | 0.7% | 2% |
| 4 px cells, 144 pictures/s | 3% | 14% |
| 1 px cells, 144 pictures/s | 2% | 15% |

Flowers costs nothing while the mouse is elsewhere, and 8 MB of memory.

It only runs on CPU time nothing else wants, so it slows down before anything else does.
[src/priority.zig](src/priority.zig) does this by leaving the terminal's session, so Ctrl+C doesn't
reach it: use `make stop`.

Moving flowers are drawn into memory that the GPU reads directly (a dmabuf made with `/dev/udmabuf`), so
the compositor copies nothing. That needs access to `/dev/udmabuf`, usually by being in the `kvm` group.
Without it, it looks the same but the compositor copies every picture.
