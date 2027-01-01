# md-pdf

PDF viewer and annotator for minidesktop. The shared Aerogel daemon serves the vendored pdf.js
viewer and opens it in the same Chromium profile as the other minidesktop tools.

![md-pdf with its tools open, showing a generated sample PDF.](../docs/screenshots/pdf.png)
*md-pdf with its tools open, showing a generated sample PDF.*

![md-pdf reading a Wikipedia article, with its annotation tools in the toolbar.](../docs/screenshots/pdf-wikipedia.png)

- `md-pdf file.pdf` opens the file in its own app window. Double-clicking a PDF does the same once
  md-pdf is the default viewer.
- pdf.js's annotation editor: highlight, free text, ink, stamp, signature, comments, undo and redo.
- **Ctrl+S** saves annotations in place. Aerogel atomically saves files named on the command line.
  Browser-picked files use the File System Access API. Read-only files use Save As.
- **Ctrl+Shift+S** saves a copy. **Ctrl+O** opens another file. The back arrow in the title bar
  returns to the open screen. Use the window controls to close the viewer.
- PDFs fill the viewer with Back and Tools on the left. **Tools** opens a Radix toolbar for navigation, zoom, annotation and export. Ctrl+Alt+G jumps to the page field. Click it again to return to reading.
- **Export** in the title bar downloads the current page or a selection such as `1, 3-5` as a
  separate PDF. The current-page button is draggable on platforms that support browser file drags.
  Use the download button to save a PDF on Linux. **Page PNG** downloads the current page as an
  image and lets you drag that image into compatible applications.
- **Export → Images on page** lists embedded raster images on the current page. Click one to
  download it as a PNG, or drag it into a compatible application.
- A file changed by another program or window since it was opened is detected before a save; you
  choose between Save As, reloading from disk, or overwriting. For a file named on the command line,
  choose it again in the picker to reload the changed version.
- The window title shows `• ` while there are unsaved changes, and closing with changes asks first.
- Scripts inside PDFs run in pdf.js's sandbox, so calculated forms and interactive documents work.
  Changes made only by a script do not count as unsaved.
- Web links open over the document. **× Back to PDF** closes the view and keeps your place and
  edits. For sites that block embedding, choose **Open in browser**.
- Recent files are kept as file handles in IndexedDB, so the open screen lists them without paths.
- "Open folder…" lists a folder's PDFs. Where Chromium refuses a folder (such as ~/Downloads),
  "Browse folder (read-only)" lists the top-level PDFs of a folder chosen with a plain file input.
  Those files open read-only: Save asks for a new file.

Large PDFs load by range through Aerogel's file endpoint or via `File.slice()` for browser handles.

## Build, install and test

From the repository root, run `bun install` once. To work from this directory:

```sh
make build             # assemble dist/
make run               # open the checkout in the shared daemon
make run FILE=x.pdf    # open a PDF in the checkout
make install           # assets, launcher, desktop entry and shared Aerogel binaries
make test              # headless browser tests and real daemon file-grant tests
make uninstall
```

Installation defaults to `~/.local`. Set `PREFIX` to install elsewhere, or `ZIG` to choose the
compiler. To choose md-pdf as the default viewer:

```sh
xdg-mime default md-pdf.desktop application/pdf
```

The launcher opens one window per PDF and resolves symbolic links before requesting access.
The [shared launcher script](../viewers/launch.sh) calls `aerogel launch` with a scoped file
grant for each named PDF.
The [configuration](aerogel.cfg.json) defines the viewer's HTTP policy. The vendor version and
hash are in [vendor/README](vendor/README). The browser tests include a 200 MB PDF.
Set `MD_PDF_BIG_MB` to change its size.
