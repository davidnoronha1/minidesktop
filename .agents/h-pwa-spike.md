# Spike: can md-pdf be a front-end-only installed web app? (experiment only, commit nothing)
Work only in /tmp/claude-1000/s/687546143716/scratchpad/pwa-spike/ (own HOME, XDG_DATA_HOME,
XDG_CONFIG_HOME, chromium profile, so no desktop entry or mime change touches the real user;
never run xdg-mime against the real HOME). Prefer headless; if a step needs a real window, say
so and keep it to a few seconds. Kill only your own processes.
Build a tiny PWA: manifest with file_handlers for application/pdf, launchQueue consumer, service
worker caching every asset, served from a localhost port; install it (CDP PWA.install, or
--install flags; read aerogel src-zig/protocol/pwa.zig for how it installs). Answer each with
evidence (commands and output), not from memory:
1. Which .desktop entry does Chromium 159 create on Linux (MimeType, Exec line)? Can our own
   .desktop run `chromium --user-data-dir=... --app-id=ID /path/file.pdf` and does launchQueue
   then deliver a FileSystemFileHandle?
2. With the HTTP server STOPPED, does it still open through the service worker?
3. Permission prompts: on open, on first createWritable; do they persist across restarts? Can a
   policy or Preferences setting in our own profile grant them?
4. Saving: is createWritable atomic; are file mode and symlinks preserved; can the page detect an
   external change before saving?
5. A second file while a window is open: new window or same (launch_handler)? Cold and warm
   open time.
6. Range reading for pdf.js via File.slice on a large file.
Report a clear verdict, what is lost compared to today's md-pdf, and what stays unverified.
