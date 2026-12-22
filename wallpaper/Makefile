ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
OPTIMIZE ?= small
PREFIX ?= $(HOME)/.local
BINDIR := $(PREFIX)/bin
APPDIR := $(PREFIX)/share/md-wallpaper
DESKTOPDIR := $(PREFIX)/share/applications
ICONDIR := $(PREFIX)/share/icons/hicolor/scalable/apps

.PHONY: all build dist testdata test e2e run install uninstall clean

all: build

build:
	$(ZIG) build --release=$(OPTIMIZE)
	python3 scripts/build_dist.py

dist:
	python3 scripts/build_dist.py

testdata:
	python3 scripts/make_testdata.py testdata

# JS unit tests (placement math, shell/KDL quoting, header parsing) in headless Chromium.
test:
	python3 scripts/unit_test.py

e2e: build testdata
	python3 scripts/e2e_test.py

run: build
	./zig-out/bin/md-wallpaper $(FILE)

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
