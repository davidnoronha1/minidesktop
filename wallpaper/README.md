# md-wallpaper

Conway's Game of Life or a garden of flowers as the desktop wallpaper, and a small base for drawing
your own: every screen is an array of pixels that [draw.zig](src/draw.zig) fills. Pure Zig, one static binary with
no libraries, about 17 MB of memory for a moving 1080p wallpaper.

```sh
make run        # over the current wallpaper, in the background; STATS=1 prints what it costs
make stop       # back to the wallpaper you had
make run PX=2 FPS=60    # pixels per cell, generations per second (0: every frame)
make run PRESET=flowers # a new garden every time; SEED=7 for the same one
make run PRESET=flowers FLOWER=tulip
make run SHADER_FILE=shaders/life.frag
make run HOLE=60        # a smaller hole around the mouse; HOLE=0 for none
make install    # to ~/.local/bin/md-wallpaper
make test       # the automaton against a plain version, and drawing at odd sizes
make watch      # compile errors as you save
```

Needs a compositor with `wlr-layer-shell` and `viewporter`, such as niri or sway. To start it with
niri, replace `swaybg` in `config.kdl` with
`spawn-at-startup "md-wallpaper"`, plus `"--px" "2" "--fps" "60"` to change the defaults.

## The mouse

Over the wallpaper itself, the mouse makes a hole of `--hole` pixels in radius. When it moves on, vines
creep back in from where they were cut and flowers open on them, or Life spreads in from the rim.
Flowers repaints only what changes, about 3 ms per picture at 1080p, and is still again soon after.
`--hole 0` turns it off, and then flowers keeps nothing in memory.

## Flowers

`--preset flowers` fills the screen with vines, leaves and `--flower` peony, daisy, rose, tulip,
bellflower or sunflower, or all of them `mixed`. It is a still picture: about 0.05 s to draw at 1080p,
then nothing. The vines and the first three flowers are from Lingdong Huang's sketch
[ornalt](https://github.com/LingDong-/dither-sketches/blob/main/ornalt.dh).

## Shaders

`md-wallpaper --shader file.frag` draws with a GLSL ES fragment shader, up to `--fps` times a second:

```glsl
#version 300 es
precision highp float;
uniform float time;             // seconds since the start
uniform int frame;              // pictures drawn before this one
uniform vec2 resolution;        // of the screen, in pixels
uniform vec2 pointer;           // the mouse, in pixels, or negative while it is elsewhere
uniform sampler2D previous;     // the last picture, black in frame 0
out vec4 color;

void main() { color = vec4(gl_FragCoord.xy / resolution, 0.5 + 0.5 * sin(time), 1); }
```

Declare only the uniforms you use: without `time`, `frame` and `previous` it is
drawn once, or when the mouse moves if it uses `pointer`.
[shaders/life.frag](shaders/life.frag) is Life, which reads its cells back from `previous`.

This runs a second program, `md-wallpaper-shader`, because it needs the graphics driver, which takes
about 40 MB of memory on NVIDIA, and 90 MB the first time it compiles a shader. `make` builds it if the headers of EGL, OpenGL ES and GBM are
installed (on Void `libglvnd-devel` and `libgbm-devel`). It draws on the GPU the compositor uses, with
`linux-dmabuf` version 4. [src/Shader.zig](src/Shader.zig) is all of the OpenGL.

## Changing it

- [src/draw.zig](src/draw.zig): the presets and the options. A field added to `Options` becomes a
  command line flag. A preset's `draw` gets a `Canvas` and returns when to draw again: `.{ .after = seconds }`, or `.still`, which
  costs nothing afterwards, not even the pixels' memory.
- [src/Life.zig](src/Life.zig): the rule and colours at the top, and the drawing.
- [src/Flowers.zig](src/Flowers.zig): the colours, and how much fits on a screen.
  [layout.zig](src/flowers/layout.zig) grows the vines, [shapes.zig](src/flowers/shapes.zig) has a
  function per flower, and [paint.zig](src/flowers/paint.zig) fills and strokes outlines.
- [src/Automaton.zig](src/Automaton.zig): the cells and their rule, a SIMD vector at a time.
- [src/main.zig](src/main.zig): screens, buffers and timing. It shares its Wayland code with
  `md-layer-proxy`, as aerogel's `wayland` module.

## It slows down when the computer is busy

It only runs on CPU time nothing else wants, so its speed shows how busy the system is. At 25
pictures/s on 16 CPU threads it stays at 25 while any are free, drops to about 20 with one busy
program per thread, and to about 8 with two. It doesn't catch up afterwards.
[src/priority.zig](src/priority.zig) does this by leaving the terminal's session, so Ctrl+C doesn't
reach it: use `make stop`.

## What it costs

Measured on one 1920x1080 144 Hz laptop screen, in percent of one CPU core. niri alone used
3-4% during these runs, which is included in its column. GPU use was not measured.

| Cells | Pictures/s | Per picture | md-wallpaper | niri |
|---|---|---|---|---|
| 4 px (default) | 30 | 0.9 ms | 3% | 7% |
| 1 px | 30 | 2.3 ms | 7% | 7% |
| 4 px | 144 | 1.0 ms | 15% | 15% |
| 1 px | 144 | 1.9 ms | 28% | 17% |

A moving picture is drawn into memory that the GPU reads directly (a dmabuf made with
`/dev/udmabuf`), so the compositor copies nothing. That needs access to `/dev/udmabuf`, usually by
being in the `kvm` group. Without it, or if the GPU refuses the memory, it looks the same but the
compositor copies every picture: niri then took about 45% at 144 pictures/s.

The same with `--shader shaders/life.frag`, measured on another day, so compare it with the CPU rows here:

| Cells | Pictures/s | On the | md-wallpaper | niri |
|---|---|---|---|---|
| 4 px | 30 | CPU | 3% | 3% |
| 4 px | 30 | GPU | 0.7% | 2% |
| 4 px | 144 | CPU | 13% | 15% |
| 4 px | 144 | GPU | 3% | 14% |
| 1 px | 144 | CPU | 34% | 11% |
| 1 px | 144 | GPU | 2% | 15% |

The graphics card, an NVIDIA RTX 3050 Ti, drew 3 to 4 W more with the shader.
