ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
OPTIMIZE ?= small
PREFIX ?= $(HOME)/.local
BINDIR := $(PREFIX)/bin
APPDIR := $(PREFIX)/share/md-wallpaper
DESKTOPDIR := $(PREFIX)/share/applications
ICONDIR := $(PREFIX)/share/icons/hicolor/scalable/apps
AEROGEL_DIR ?= ../aerogel

.PHONY: all build dist testdata test e2e run install uninstall clean

all: build

build: dist
	$(ZIG) build --release=$(OPTIMIZE)

WEB_FILES := index.html md-wallpaper.css md-wallpaper.js library.js thumbs.js viewer.js wallpaper.js \
	imageinfo.js swaybg-math.js backends.js manifest.json icon.svg

dist:
	rm -rf dist
	mkdir -p dist
	cp $(addprefix web/,$(WEB_FILES)) aerogel.cfg.json dist/

testdata:
	python3 scripts/make_testdata.py testdata

# JS unit tests (placement math, shell/KDL quoting, header parsing) in headless Chromium.
test:
	python3 scripts/unit_test.py

e2e: build testdata
	python3 scripts/e2e_test.py

# Opens the app from this checkout (no install). Builds the aerogel daemon from the
# submodule and runs it from there. Its web app profile is aerogel's own (webapps/ under
# aerogel's data folder), the same one `make install` uses. FILE is an image opened
# read-only; without it the start page is shown.
run: build
	$(MAKE) -C $(AEROGEL_DIR) build
	env MD_WALLPAPER_APP_DIR=$(CURDIR)/dist \
		PATH=$(abspath $(AEROGEL_DIR))/zig-out/bin:$$PATH \
		./zig-out/bin/md-wallpaper $(if $(FILE),"$(abspath $(FILE))")

install: build
	install -d $(BINDIR) $(APPDIR) $(DESKTOPDIR) $(ICONDIR)
	install -m 755 zig-out/bin/md-wallpaper $(BINDIR)/md-wallpaper
	rm -rf $(APPDIR)
	cp -r dist $(APPDIR)
	install -m 644 md-wallpaper.desktop $(DESKTOPDIR)/md-wallpaper.desktop
	install -m 644 web/icon.svg $(ICONDIR)/md-wallpaper.svg
	@echo "Installed md-wallpaper to $(BINDIR)/md-wallpaper and assets to $(APPDIR)"

uninstall:
	rm -f $(BINDIR)/md-wallpaper
	rm -rf $(APPDIR)
	rm -f $(DESKTOPDIR)/md-wallpaper.desktop
	rm -f $(ICONDIR)/md-wallpaper.svg
	@echo "Uninstalled md-wallpaper."

clean:
	rm -rf zig-out .zig-cache dist testdata
