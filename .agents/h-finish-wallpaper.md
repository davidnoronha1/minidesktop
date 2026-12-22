# Make md-wallpaper a front-end-only web app (like pdf/). Edit ONLY wallpaper/. Read haiku-common.md too.
The user's words: "md-wallpaper showing default chrome UI", FSA "refuses to open ~/Downloads", "entirely front end".
1. No Zig binary, no aerogel daemon, no bridge: delete src/, build.zig, build.zig.zon, aerogel.cfg.json if unused.
2. Make it installable: service worker precaching all assets (see pdf/web/sw.js and pdf/scripts/build_dist.py or its sh
   replacement), manifest with id, display standalone, file_handlers for image types; receive files via launchQueue.
3. `make run [FILE=img]`: `$(AEROGEL) app --dir dist --port 5190 [--file "$(FILE)"]` (see aerogel/docs/web_app.md; build
   aerogel like pdf/Makefile does). `make install`: `aerogel install-pwa` + sh launcher.in + .desktop, as pdf/ does.
   Profile ${XDG_DATA_HOME:-~/.local/share}/aerogel/webapps. No Python except tests and test data.
4. Folders Chromium blocks in showDirectoryPicker (~/Downloads, home): offer a fallback `<input type=file webkitdirectory>`
   button (and drop via webkitGetAsEntry) that lists the images read-only, with a one-line explanation. It cannot be
   detected reliably from the error (blocked pick ends in AbortError), so show the button on the start page.
5. Update tests and README; `make build test e2e` must pass, headless only, on a free port (never 5189/5190), temp HOME.
Do not commit; report what changed and what you did not verify.
