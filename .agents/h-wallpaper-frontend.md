# Task: rewrite md-wallpaper as a front-end-only image viewer (only wallpaper/, and the VISION.md row)
User: "instead of implementing fs yourself, just use the file system access api and ask me to open
a folder (not all the pictures I want are in ~/Pictures); instead of purely a wallpaper thing you
can use it as an image viewer; remove all that wayland and x11 code; keep a dropdown and by
default assume 1080p unless it is very simple to get the desktop resolution from chrome; keep the
preview of the different wallpaper layouts; this should make it entirely front end!"
- Delete src/{wayland,x11,outputs,session,pixbuf,swaybg}.zig, src/c/, native/, their tests,
  build steps and build dependencies. All logic in web/. The only Zig left is a minimal launcher
  (aerogel.client through the shared daemon, standalone fallback), with no extern "c" or
  std.os.linux; no native library, no builtinFs, no function permissions.
- Viewer: "Open folder" via showDirectoryPicker (read-only); remember the handle in IndexedDB and
  re-request permission on a click next time. Thumbnail grid (lazy, off the main thread with
  createImageBitmap resize; revoke object URLs; a folder of thousands must stay responsive),
  large view with fit / 100% / zoom / pan, arrow-key navigation, Esc back. Dimensions and size.
- `md-wallpaper photo.jpg` (e.g. from Thunar) opens that image via an explicit read-only launch
  grant (LaunchOptions.files -> launchArgs.files; see docs/files.md). Keep the .desktop file
  correct; never run xdg-mime.
- Wallpaper mode: keep the layout previews (all modes, correct placement maths from
  web/backends.js) and the copy-the-command output. Resolution dropdown, default
  Math.round(screen.width*devicePixelRatio) x same for height ("this screen"), then common sizes
  and custom; 1920x1080 if unavailable. Setter dropdown (swaybg default, others from
  backends.js), remembered. Never run a setter or edit any config.
- The browser gives no absolute paths: ask once per folder for its path (text field, remembered
  with the handle), use it to build commands with correct shell quoting, and show a clear
  placeholder until it is filled. A launch-argument image already has its path.
- Tests: JS logic (placement, quoting) plus a headless e2e; showDirectoryPicker cannot be driven,
  so inject an OPFS directory handle (navigator.storage.getDirectory()). Never open windows on
  the user's screen for tests; use your own XDG_RUNTIME_DIR/XDG_DATA_HOME. Look at screenshots
  of your UI and fix layout problems. Update README and docs image; report line counts
  before/after.
- Another agent is changing aerogel and the minidesktop/aerogel submodule at the same time: do
  not touch them; if the build breaks inside aerogel, wait and retry.
