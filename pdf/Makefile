# md-pdf: a front-end-only installed web app (pdf.js + File System Access API).
# No compiler, no server at run time. `make install` only needs headless Chromium once.

PREFIX ?= $(HOME)/.local
XDG_DATA_HOME ?= $(HOME)/.local/share
# Shared profile for every installed web app, next to aerogel's own browser profiles. `make install`
# and `make run` both use it. Nothing run-time is written into the repository.
WEBAPPS ?= $(XDG_DATA_HOME)/aerogel/webapps
BINDIR := $(PREFIX)/bin
DESKTOPDIR := $(PREFIX)/share/applications
ICONDIR := $(PREFIX)/share/icons/hicolor/scalable/apps
CHROMIUM ?= $(shell command -v chromium 2>/dev/null || echo /usr/bin/chromium)
# aerogel does the install-time work (serve, wait for the service worker, install headless).
# It is needed only by `make install`, `make run FILE=...` and `make test`. The default is the
# aerogel submodule, built on demand; set AEROGEL=... to use another build.
AEROGEL_SRC ?= $(CURDIR)/../aerogel
AEROGEL_DEFAULT := $(AEROGEL_SRC)/zig-out/bin/aerogel
AEROGEL ?= $(AEROGEL_DEFAULT)
ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
# The installed app's identity is its origin, so this port must stay fixed.
PORT ?= 5189
PYTHON ?= python3
FILE ?=

.PHONY: all build dist testdata install uninstall run test aerogel-build clean

all: build

build dist:
	sh scripts/build_dist.sh

testdata:
	$(PYTHON) scripts/make_sample_pdf.py testdata/sample.pdf

# Builds the aerogel submodule when AEROGEL is left at its default. Always runs zig build (quick
# when nothing changed), so a binary older than the submodule's sources is never used.
aerogel-build:
ifeq ($(AEROGEL),$(AEROGEL_DEFAULT))
	@test -f "$(AEROGEL_SRC)/build.zig" || { echo "md-pdf: aerogel is missing; run: git submodule update --init aerogel" >&2; exit 1; }
	cd "$(AEROGEL_SRC)" && "$(ZIG)" build -Doptimize=ReleaseSafe
endif

# Serves dist/ on localhost:PORT for the life of the window. Without FILE nothing is installed.
# With FILE, the working copy is installed into the shared profile first (Chromium delivers files
# only to an installed web app), replacing the installed md-pdf, and then opened. Neither writes to
# ~/.local/bin or the desktop entries.
run: build aerogel-build
ifneq ($(FILE),)
	@echo "md-pdf: WARNING: this installs the working-copy version of md-pdf into the shared web app"
	@echo "profile, replacing the installed md-pdf app. To restore the installed version, run"
	@echo "make install from the version you want (it installs the same way)."
endif
	"$(AEROGEL)" app --dir dist --port $(PORT) --profile "$(WEBAPPS)" --browser "$(CHROMIUM)" $(if $(FILE),--file "$(FILE)")

# Serves dist/ on localhost only while installing, installs headless, then writes our launcher
# and desktop entry. Re-running updates the cached app (the cache name is a hash of dist/).
install: build aerogel-build
	@test -x "$(CHROMIUM)" || { echo "md-pdf: Chromium not found at $(CHROMIUM); set CHROMIUM=..." >&2; exit 1; }
	APP_ID=$$("$(AEROGEL)" install-pwa --dir dist --port $(PORT) --profile "$(WEBAPPS)" --browser "$(CHROMIUM)") && \
	install -d "$(BINDIR)" "$(DESKTOPDIR)" "$(ICONDIR)" && \
	sed -e "s|@APP_ID@|$$APP_ID|" -e "s|@PROFILE@|$(WEBAPPS)|" -e "s|@CHROMIUM@|$(CHROMIUM)|" launcher.in > "$(BINDIR)/md-pdf" && \
	chmod 755 "$(BINDIR)/md-pdf" && \
	install -m 644 md-pdf.desktop "$(DESKTOPDIR)/md-pdf.desktop" && \
	install -m 644 web/icon.svg "$(ICONDIR)/md-pdf.svg" && \
	echo "Installed md-pdf web app ($$APP_ID) and launcher $(BINDIR)/md-pdf"
	@echo "To make md-pdf the default PDF viewer, run this yourself (make never changes it):"
	@echo "  xdg-mime default md-pdf.desktop application/pdf"

uninstall:
	"$(AEROGEL)" install-pwa --uninstall --profile "$(WEBAPPS)" --port $(PORT) --browser "$(CHROMIUM)" || true
	-unlink "$(BINDIR)/md-pdf"
	-unlink "$(DESKTOPDIR)/md-pdf.desktop"
	-unlink "$(ICONDIR)/md-pdf.svg"
	@echo "Uninstalled md-pdf (default mime associations were not changed; profile kept at $(WEBAPPS))."

# End-to-end tests in headless Chromium, in temporary HOME and XDG directories.
test: build aerogel-build
	AEROGEL="$(AEROGEL)" CHROMIUM="$(CHROMIUM)" $(PYTHON) scripts/md_pdf_e2e.py

clean:
	-rm -r dist
