# Task: `make run` for the tools, and a start page when no file is given
## md-pdf part (pdf/ only)
- `make run [FILE=x.pdf]`: from a fresh checkout, builds what is needed (aerogel from the
  minidesktop/aerogel submodule for the install step), installs into a local, git-ignored
  directory (pdf/.run/, own profile and XDG dirs; never the real ~/.local), and opens the app.
- No file: a start page with "Open file", "Open folder" (lists the PDFs inside; click to open,
  a way back), and drag and drop of a file OR folder (DataTransferItem.getAsFileSystemHandle),
  plus recent files. Drop also works while a document is open. A file opened by drop or picker
  must still save in place.
## md-wallpaper part (wallpaper/), and `make run` for dialog/ and archive/ (Makefile + README only)
- wallpaper: `make run [FILE=image]`. Start page with "Open folder", "Select file" (single
  image, viewer + wallpaper preview), and drag and drop of a file or folder, also while browsing.
  A single picked/dropped file has no path: keep the assumed $HOME/Pictures/<name> rule.
- dialog: `make run` shows a sample dialog. archive: `make run FILE=archive` mounts it the way
  `make`'s binary normally does (a sample archive from testdata if FILE is empty); say in the
  README how to unmount.
Test headless (drag and drop can be driven with OPFS handles / synthetic events; say what is
faked). `make run` itself opens a window: check it with `make -n` or a headless override
variable, not on the user's screen.

## Correction from the user: one folder, nothing in the repo
"why not just keep one folder for all these installations and runtime files? don't store in the
repo." No pdf/.run/ or any runtime/profile/install state inside the repo. Everything the tools
create goes under ${XDG_DATA_HOME:-$HOME/.local/share}/minidesktop/ (web app profile: webapps/,
shared by `make install` and `make run`; build output such as dist/ and zig-out/ stays as is).
Point XDG_DATA_HOME there for the Chromium install step so its desktop entry and icons land
inside it too. Only the command (~/.local/bin) and our .desktop file
(~/.local/share/applications) live outside, from `make install`; `make run` writes neither.
Tests still use temporary HOME/XDG.

## Further correction (overrides the folder path above)
Web app profiles belong in aerogel's folder: ${XDG_DATA_HOME:-$HOME/.local/share}/aerogel/webapps,
next to aerogel's browser/ and daemon-browser/. Do not create a minidesktop/ data folder.
`make install` and `make run` both use that one profile. Update Makefiles, launcher, README and
any existing reference to minidesktop/webapps.
