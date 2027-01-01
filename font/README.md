# md-font

A font viewer for [minidesktop](../VISION.md): installed fonts and font files, each weight, the
metrics, and every character. It opens in the shared aerogel daemon, like the other viewers, and
has no Zig of its own.

![md-font, opened font files (sample fonts).](../docs/screenshots/font.png)
*md-font with font files open (sample fonts).*

<p align="center">
  <img src="../docs/screenshots/font-inspect.png" alt="Inspecting EnvyCodeR Nerd Font with its ascent, cap height, x-height, baseline and descent" width="49%" />
  <img src="../docs/screenshots/font-characters.png" alt="Browsing the characters of Noto Color Emoji by Unicode block" width="49%" />
</p>

```sh
md-font                 # installed fonts and any you open
md-font Inter.ttf a.otf # open font files; double-clicking one does the same once md-font is the default
make -C font install    # or make install TOOLS=font from the top
```

Open files with **Open files…** or by dropping them on the window: `.ttf`, `.otf`, `.woff` and
`.woff2`. **Browse installed fonts** asks the browser for permission to list the fonts installed on your system.

Pick a family to see it in four tabs:

- **Type:** your own text at any size, line height and letter spacing, with artificial bold and
  italic to compare with the real faces.
- **Weights:** every weight or named instance, the real face, the browser's artificial one, or both side by side.
- **Inspect:** letters at large sizes, with guides for the ascent, cap height,
  x-height, baseline and descent, and the glyphs' vector outlines and control points.
- **Characters:** every character by Unicode block, searchable by block, character or `U+` code.
  Pick one to copy it or inspect it.

The page is [ui/font/](../ui/font/), and [fonts.ts](src/fonts.ts) reads fonts with fontkit.
