# md-wallpaper

Conway's Game of Life, a garden of flowers, an image or a GLSL shader of your own as the desktop
wallpaper. Still by default, for as little memory as possible, or moving with `--live`. One binary.

![md-wallpaper's window, editing a live shader.](../docs/screenshots/wallpaper.png)
*md-wallpaper's window, editing a live shader.*

![md-wallpaper's window with the Game of Life shader open, its speed and mouse hole settings, and a live preview.](../docs/screenshots/wallpaper-life.png)

```sh
make run        # over the current wallpaper, in the background; STATS=1 prints what it costs
make run LIVE=1 # moving
make stop       # back to the wallpaper you had
make run FPS=60         # generations per second (0: every frame)
make run PRESET=flowers # a new garden every time; SEED=7 for the same one
make run PRESET=flowers FLOWER=tulip
make run PRESET=flowers SPACING=180 # percent; 135 if left out, 100 for close together
make run SHADER_FILE=my.frag
make run IMAGE=photo.ppm
make run WALL=my.wall
make run LIVE=1 HOLE=60 # a smaller hole around the mouse; HOLE=0 for none
make install    # to ~/.local/bin, and into md-launch
make test       # flowers at odd sizes and with the mouse, .wall files, and the window
make watch      # compile errors as you save
```

Needs a compositor with `wlr-layer-shell` and `viewporter`, such as niri or sway. To start it with
niri, replace `swaybg` in `config.kdl` with
`spawn-at-startup "md-wallpaper"`, which shows the wallpaper you had last.

## The window

"Wallpaper" in md-launch, or `md-wallpaper --window`, opens a window to choose one: Life, flowers, an image
of any kind that the browser can show, or a shader to edit. A shader, Life's too, is drawn in the window as
it will look, and the window says at once what is wrong with one that doesn't compile. Nothing on the desktop
changes until "Apply", and that only takes a shader that compiles. With "Apply live" every change goes to the
desktop as it is made instead, and the desktop is the preview.

"Save" keeps it as a `.wall` file in `~/Pictures/Wallpapers`, and below is the command that shows the same
wallpaper. "Put back" shows what you had when the window opened, and "Turn off" ends md-wallpaper, so that
one of another program shows again.

The window is a web page, in [window/](window/) and [ui/wallpaper/](../ui/wallpaper/), in aerogel's shared
browser. [window/native.zig](window/native.zig) does what it can't do itself: start md-wallpaper, and get
pictures from `md-wallpaper --preview`. That draws them on the GPU, as the browser runs without one to save
memory, and ends some seconds after the window stops asking, which unloads the graphics driver.
[src/Preview.zig](src/Preview.zig) is how. Any program can start md-wallpaper with `--wait`, which returns
once the wallpaper shows, or with what is wrong. `md-wallpaper --status` prints `live`, `still` or `none`,
and `--stop` ends the one that runs.

While it is live, a change of a shader shows within milliseconds: `md-wallpaper --edit JSON` hands it to the
one that runs, which has the graphics driver loaded, and that goes on with it only if it compiles.
[src/Edit.zig](src/Edit.zig) is how. Opening the editor therefore turns on "Live".

## Still and live

- `md-wallpaper` shows a still picture. It draws it once and then only sleeps: it doesn't look at the
  mouse or at changes to its files.
- `md-wallpaper --live` moves, and makes room for the mouse. It shows changes to its `.wall`, shader or
  image as you save them. A shader that doesn't compile leaves the last one there.

In md-launch they are also "Still wallpaper" and "Live wallpaper". Going from live to still keeps what is on
the screen at that moment. Otherwise a shader's still picture is how it looks after 10 seconds.

Only one runs at a time: a new one ends the old one once it shows its first picture. Which wallpaper you
had last is in `~/.local/share/aerogel/md-wallpaper`.

## .wall files

A `.wall` file is everything one wallpaper needs, to keep or to give away:

```sh
md-wallpaper --save my.wall                                        # the one you have now
md-wallpaper --image photo.ppm --shader my.frag --save my.wall     # another
md-wallpaper my.wall
```

It is a `.tar.gz` of `wall.json` (the options), and `shader.frag` and `image.ppm` if it has them. A shader
runs on your GPU, where a bad one can freeze the screen, so look at those from others first.

The window takes any image. On the command line it has to be a binary PPM file, which every image converter writes: `ffmpeg -i photo.jpg photo.ppm`.
It fills the screen, cut off at the sides that don't fit.

## The mouse

With `--live`, the mouse makes a hole of `--hole` pixels in radius. When it moves on, vines
creep back in from where they were cut and flowers open on them, or Life spreads in from the rim.
Flowers repaints only what changes, about 4 ms per picture at 1080p, and is still again soon after.
`--hole 0` turns it off.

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
uniform sampler2D image;        // from --image; its size is textureSize(image, 0)
out vec4 color;

void main() { color = vec4(gl_FragCoord.xy / resolution, 0.5 + 0.5 * sin(time), 1); }
```

Declare only the uniforms you use: without `time`, `frame` and `previous` it is
drawn once, or when the mouse moves if it uses `pointer`.
[shaders/life.frag](shaders/life.frag) is Life, which reads its cells back from `previous`. Its rule,
colours and cell size are at the top, and it is built into the program, so `make` again after a change.

The graphics driver is only loaded to draw a shader, and takes about 25 MB of memory, more the first time
it compiles one. For a still wallpaper a child process does that, and ends. The headers of EGL, OpenGL ES
and GBM are needed to build (on Void `libglvnd-devel` and `libgbm-devel`). It draws on the GPU the compositor uses, with
`linux-dmabuf` version 4. [src/Shader.zig](src/Shader.zig) is all of the OpenGL.

## Changing it

- [shaders/life.frag](shaders/life.frag): Life.
- [src/Wall.zig](src/Wall.zig): what is in a `.wall` file.
- [window/src/](window/src/): the window's side of `.wall` files, and what it asks of the desktop.
- [src/Instance.zig](src/Instance.zig): replacing the one that runs, and the files it keeps.
- [src/Edit.zig](src/Edit.zig): taking edits while it runs.
- [src/Options.zig](src/Options.zig): the options, each a command line flag.
- [src/Flowers.zig](src/Flowers.zig): the colours, and how much fits on a screen.
  [layout.zig](src/flowers/layout.zig) grows the vines, [shapes.zig](src/flowers/shapes.zig) has a
  function per flower, and [paint.zig](src/flowers/paint.zig) fills and strokes outlines.
- [src/main.zig](src/main.zig): screens, buffers and timing. It shares its Wayland code with
  `md-layer-proxy`, as aerogel's `wayland` module.

## What it costs

Measured on one 1920x1080 144 Hz laptop screen with an NVIDIA RTX 3050 Ti, in percent of one CPU core:

| Life, live | md-wallpaper | niri |
|---|---|---|
| 4 px cells, 30 pictures/s (default) | 0.7% | 2% |
| 4 px cells, 144 pictures/s | 3% | 14% |
| 1 px cells, 144 pictures/s | 2% | 15% |

Still wallpapers cost nothing. Their memory, on a 936x1014 screen:

| | its share of memory | of that, used by nothing else |
|---|---|---|
| a shader or an image, still | 3 to 4 MB | 1 MB |
| flowers, still | 5 MB | 3 MB |
| Life, live | 55 MB | 26 MB |

After its first picture it only runs on CPU time nothing else wants, so it slows down before anything else does.
[src/priority.zig](src/priority.zig) does this by leaving the terminal's session, so Ctrl+C doesn't
reach it: use `make stop`.

Moving flowers are drawn into memory that the GPU reads directly (a dmabuf made with `/dev/udmabuf`), so
the compositor copies nothing. That needs access to `/dev/udmabuf`, usually by being in the `kvm` group.
Without it, it looks the same but the compositor copies every picture.
