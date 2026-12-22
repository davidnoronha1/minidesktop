ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
OPTIMIZE ?= ReleaseFast
PREFIX ?= $(HOME)/.local
BINDIR := $(PREFIX)/bin
APPDIR := $(PREFIX)/share/md-pdf
DESKTOPDIR := $(PREFIX)/share/applications
ICONDIR := $(PREFIX)/share/icons/hicolor/scalable/apps

.PHONY: all build dist testdata test run install uninstall clean

all: build

build:
	$(ZIG) build -Doptimize=$(OPTIMIZE)
	python3 scripts/build_dist.py

dist:
	python3 scripts/build_dist.py

testdata:
	python3 scripts/make_sample_pdf.py testdata/sample.pdf

test:
	$(ZIG) build test --summary all

run: build
	./zig-out/bin/md-pdf $(FILE)

install: build
	install -d $(BINDIR) $(APPDIR) $(DESKTOPDIR) $(ICONDIR)
	install -m 755 zig-out/bin/md-pdf $(BINDIR)/md-pdf
	rm -rf $(APPDIR)
	cp -r dist $(APPDIR)
	install -m 644 md-pdf.desktop $(DESKTOPDIR)/md-pdf.desktop
	install -m 644 web/icon.svg $(ICONDIR)/md-pdf.svg
	@echo "Installed md-pdf to $(BINDIR)/md-pdf and assets to $(APPDIR)"
	@echo "To make md-pdf your default PDF viewer, run:"
	@echo "  xdg-mime default md-pdf.desktop application/pdf"

uninstall:
	rm -f $(BINDIR)/md-pdf
	rm -rf $(APPDIR)
	rm -f $(DESKTOPDIR)/md-pdf.desktop
	rm -f $(ICONDIR)/md-pdf.svg
	@echo "Uninstalled md-pdf (default mime associations were not changed)."

clean:
	rm -rf zig-out .zig-cache dist
