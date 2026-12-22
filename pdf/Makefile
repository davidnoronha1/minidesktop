# md-pdf: a front-end-only installed web app (pdf.js + File System Access API).
# No compiler, no server at run time. `make install` only needs headless Chromium once.

PREFIX ?= $(HOME)/.local
XDG_DATA_HOME ?= $(HOME)/.local/share
export XDG_DATA_HOME
BINDIR := $(PREFIX)/bin
DESKTOPDIR := $(PREFIX)/share/applications
ICONDIR := $(PREFIX)/share/icons/hicolor/scalable/apps
# Shared profile for every installed web app; never the user's own Chromium profile.
WEBAPPS ?= $(XDG_DATA_HOME)/minidesktop/webapps
CHROMIUM ?= $(shell command -v chromium 2>/dev/null || echo /usr/bin/chromium)
# aerogel does the install-time work (serve, wait for the service worker, install headless).
# It is needed only by `make install` and `make uninstall`, never by the installed app.
AEROGEL ?= aerogel
# The installed app's identity is its origin, so this port must stay fixed.
PORT ?= 5189
PYTHON ?= python3

.PHONY: all build dist testdata install uninstall clean

all: build

build dist:
	$(PYTHON) scripts/build_dist.py

testdata:
	$(PYTHON) scripts/make_sample_pdf.py testdata/sample.pdf

# Serves dist/ on localhost only while installing, installs headless, then writes our launcher
# and desktop entry. Re-running updates the cached app (the cache name is a hash of dist/).
install: build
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

clean:
	-rm -r dist
