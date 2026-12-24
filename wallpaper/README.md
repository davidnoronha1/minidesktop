# md-wallpaper

Conway's Game of Life as the desktop wallpaper, and a small base for drawing your own: every
screen is an array of pixels that [draw.zig](src/draw.zig) fills. Pure Zig, one static binary with
no libraries, about 9 MB of memory for a moving 1080p wallpaper.

```sh
make run        # over the current wallpaper until Ctrl+C, printing what it costs
make install    # to ~/.local/bin/md-wallpaper
make test       # the automaton against a plain version, and drawing at odd sizes
make watch      # compile errors as you save
```

Needs a compositor with `wlr-layer-shell` and `viewporter`, such as niri or sway. To start it with
niri, replace `swaybg` in `config.kdl` with `spawn-at-startup "md-wallpaper"`.

## Changing it

- [src/draw.zig](src/draw.zig): cell size, speed, rule and colours at the top, and the drawing.
  `draw` gets a `Canvas` and returns when to draw again: `.{ .after = seconds }`, or `.still`, which
  costs nothing afterwards, not even the pixels' memory.
- [src/Automaton.zig](src/Automaton.zig): the cells and their rule, a SIMD vector at a time.
- [src/main.zig](src/main.zig): screens, buffers and timing. It shares its Wayland code with
  `md-layer-proxy`, as aerogel's `wayland` module.

## What it costs

Measured on one 1920x1080 144 Hz laptop screen, in percent of one CPU core. niri alone used
1-7% during these runs, which is included in its column. GPU use was not measured.

| Cells | Pictures/s | Per picture | md-wallpaper | niri |
|---|---|---|---|---|
| 4 px (default) | 30 | 1.0 ms | 3% | 12% |
| 1 px | 30 | 3.5 ms | 10% | 12% |
| 4 px | 144 | 0.9 ms | 13% | 36% |
| 1 px | 144 | 2.7 ms | 39% | 34% |

The compositor uploads the whole picture each time, so the rate matters more than the cells do.
