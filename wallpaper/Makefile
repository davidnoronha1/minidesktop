# md-wallpaper: a front-end-only installed web app (image viewer + wallpaper layout previews).
# No compiler and no server at run time. The only native piece is aerogel's `app` and
# `install-pwa` commands, used by `make run` and `make install`.

PREFIX ?= $(HOME)/.local
XDG_DATA_HOME ?= $(HOME)/.local/share
# Shared profile for every installed web app, next to aerogel's own browser profiles.
WEBAPPS ?= $(XDG_DATA_HOME)/aerogel/webapps
BINDIR := $(PREFIX)/bin
DESKTOPDIR := $(PREFIX)/share/applications
ICONDIR := $(PREFIX)/share/icons/hicolor/scalable/apps
CHROMIUM ?= $(shell command -v chromium 2>/dev/null || echo /usr/bin/chromium)
# The default is the aerogel submodule, built on demand; set AEROGEL=... to use another build.
AEROGEL_SRC ?= $(CURDIR)/../aerogel
AEROGEL_DEFAULT := $(AEROGEL_SRC)/zig-out/bin/aerogel
AEROGEL ?= $(AEROGEL_DEFAULT)
ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
# The installed app's identity is its origin, so this port must stay fixed.
PORT ?= 5190
PYTHON ?= python3
FILE ?=

WEB_FILES := index.html md-wallpaper.css md-wallpaper.js library.js screen.js imageinfo.js tiff.js tiff-worker.js swaybg-math.js backends.js manifest.json icon.svg

.PHONY: all build dist testdata test e2e run install uninstall aerogel-build clean

all: build

build: dist

# dist/ is the whole app. sw.js gets the list of every file (with a hash of their contents as the
# cache name), so an installed copy runs offline from its cache alone.
dist:
	rm -rf dist
	mkdir -p dist
	cp $(addprefix web/,$(WEB_FILES)) dist/
	cp -Rp web/components web/vendor ../ui dist/
	cd dist && \
	files=$$(find . -type f | LC_ALL=C sort | sed 's|^\./||') && \
	cache="md-wallpaper-$$(for f in $$files; do printf '%s\n' "$$f"; cat "$$f"; done | sha256sum | cut -c1-16)" && \
	assets=$$(printf '%s\n' "/" $$(printf '%s\n' $$files | sed 's|^|/|') | awk 'BEGIN{printf "["} {printf "%s\"%s\"", (NR>1?",":""), $$0} END{print "]"}') && \
	sed -e "s|__MANIFEST__|{\"cache\":\"$$cache\",\"assets\":$$assets}|" ../web/sw.js > sw.js && \
	echo "Assembled dist/ ($$(echo $$files | wc -w) files, cache $$cache)"

testdata:
	$(PYTHON) scripts/make_testdata.py testdata

# Builds the aerogel submodule when AEROGEL is left at its default. Always runs zig build (quick
# when nothing changed), so a binary older than the submodule's sources is never used.
aerogel-build:
ifeq ($(AEROGEL),$(AEROGEL_DEFAULT))
	@test -f "$(AEROGEL_SRC)/build.zig" || { echo "md-wallpaper: aerogel is missing; run: git submodule update --init aerogel" >&2; exit 1; }
	cd "$(AEROGEL_SRC)" && "$(ZIG)" build -Doptimize=ReleaseSafe
endif

# JS unit tests (placement math, shell/KDL quoting, header parsing) in headless Chromium.
test: build
	$(PYTHON) scripts/unit_test.py

# Headless Chromium end to end: picker shims, thumbnails, viewer, layouts, the launch path and
# the folder fallback. Writes screenshots into docs/.
e2e: build testdata
	$(PYTHON) scripts/e2e_test.py

# Without FILE, nothing is installed: dist/ is served for the life of the window.
# With FILE, the app is installed into the shared profile first (Chromium needs an installed
# web app to receive files). Neither writes to ~/.local or the desktop entries.
run: build aerogel-build
	"$(AEROGEL)" app --dir dist --port $(PORT) --profile "$(WEBAPPS)" --browser "$(CHROMIUM)" $(if $(FILE),--file "$(FILE)")

# Serves dist/ on localhost only while installing, installs headless, then writes our launcher
# and desktop entry. Re-running updates the cached app (the cache name is a hash of dist/).
install: build aerogel-build
	@test -x "$(CHROMIUM)" || { echo "md-wallpaper: Chromium not found at $(CHROMIUM); set CHROMIUM=..." >&2; exit 1; }
	APP_ID=$$("$(AEROGEL)" install-pwa --dir dist --port $(PORT) --profile "$(WEBAPPS)" --browser "$(CHROMIUM)") && \
	install -d "$(BINDIR)" "$(DESKTOPDIR)" "$(ICONDIR)" && \
	sed -e "s|@APP_ID@|$$APP_ID|" -e "s|@PROFILE@|$(WEBAPPS)|" -e "s|@CHROMIUM@|$(CHROMIUM)|" launcher.in > "$(BINDIR)/md-wallpaper" && \
	chmod 755 "$(BINDIR)/md-wallpaper" && \
	install -m 644 md-wallpaper.desktop "$(DESKTOPDIR)/md-wallpaper.desktop" && \
	install -m 644 web/icon.svg "$(ICONDIR)/md-wallpaper.svg" && \
	echo "Installed md-wallpaper web app ($$APP_ID) and launcher $(BINDIR)/md-wallpaper"

uninstall:
	"$(AEROGEL)" install-pwa --uninstall --profile "$(WEBAPPS)" --port $(PORT) --browser "$(CHROMIUM)" || true
	-unlink "$(BINDIR)/md-wallpaper"
	-unlink "$(DESKTOPDIR)/md-wallpaper.desktop"
	-unlink "$(ICONDIR)/md-wallpaper.svg"
	@echo "Uninstalled md-wallpaper (profile kept at $(WEBAPPS))."

clean:
	rm -rf dist testdata
