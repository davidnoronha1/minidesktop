# md-wallpaper

Conway's Game of Life as the desktop wallpaper, and a small base for drawing your own: every
screen is an array of pixels that [draw.zig](src/draw.zig) fills. Pure Zig, one static binary with
no libraries, about 17 MB of memory for a moving 1080p wallpaper.

```sh
make run        # over the current wallpaper, in the background; STATS=1 prints what it costs
make stop       # back to the wallpaper you had
make run PX=2 FPS=60    # pixels per cell, generations per second (0: every frame)
make install    # to ~/.local/bin/md-wallpaper
make test       # the automaton against a plain version, and drawing at odd sizes
make watch      # compile errors as you save
```

Needs a compositor with `wlr-layer-shell` and `viewporter`, such as niri or sway. To start it with
niri, replace `swaybg` in `config.kdl` with
`spawn-at-startup "md-wallpaper"`, plus `"--px" "2" "--fps" "60"` to change the defaults.

## Changing it

- [src/draw.zig](src/draw.zig): default size and speed, rule and colours at the top, and the drawing.
  A field added to `Options` becomes a command line flag.
  `draw` gets a `Canvas` and returns when to draw again: `.{ .after = seconds }`, or `.still`, which
  costs nothing afterwards, not even the pixels' memory.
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
