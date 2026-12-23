# Shared by the Makefiles of the installed web apps (md-pdf, md-wallpaper). The app sets NAME,
# ENV_PREFIX (of its launcher's variables) and PORT, has a `build` target that assembles dist/,
# web/icon.svg and $(NAME).desktop, and then includes this file. It may set RUN_NOTE and
# INSTALL_NOTE (recipe lines) and UNINSTALL_NOTE.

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
# It is needed only to run, install and test. The default is the aerogel submodule, built on
# demand; set AEROGEL=... to use another build.
AEROGEL_SRC ?= $(CURDIR)/../aerogel
AEROGEL_DEFAULT := $(AEROGEL_SRC)/zig-out/bin/aerogel
AEROGEL ?= $(AEROGEL_DEFAULT)
ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
PYTHON ?= python3
FILE ?=

.PHONY: install uninstall run aerogel-build

# Builds the aerogel submodule when AEROGEL is left at its default. Always runs zig build (quick
# when nothing changed), so a binary older than the submodule's sources is never used.
aerogel-build:
ifeq ($(AEROGEL),$(AEROGEL_DEFAULT))
	@test -f "$(AEROGEL_SRC)/build.zig" || { echo "$(NAME): aerogel is missing; run: git submodule update --init aerogel" >&2; exit 1; }
	cd "$(AEROGEL_SRC)" && "$(ZIG)" build -Doptimize=ReleaseSafe
endif

# Without FILE, nothing is installed: dist/ is served on localhost:PORT for the life of the window.
# With FILE, the working copy is installed into the shared profile first (Chromium delivers files
# only to an installed web app), and then opened. Neither writes to ~/.local or the desktop entries.
run: build aerogel-build
	$(RUN_NOTE)
	"$(AEROGEL)" app --dir dist --port $(PORT) --profile "$(WEBAPPS)" --browser "$(CHROMIUM)" $(if $(FILE),--file "$(FILE)")

# Serves dist/ on localhost only while installing, installs headless, then writes our launcher
# and desktop entry. Re-running updates the cached app (the cache name is a hash of dist/).
install: build aerogel-build
	@test -x "$(CHROMIUM)" || { echo "$(NAME): Chromium not found at $(CHROMIUM); set CHROMIUM=..." >&2; exit 1; }
	APP_ID=$$("$(AEROGEL)" install-pwa --dir dist --port $(PORT) --profile "$(WEBAPPS)" --browser "$(CHROMIUM)") && \
	install -d "$(BINDIR)" "$(DESKTOPDIR)" "$(ICONDIR)" && \
	sed -e "s|@NAME@|$(NAME)|g" -e "s|@ENV_PREFIX@|$(ENV_PREFIX)|g" -e "s|@APP_ID@|$$APP_ID|" -e "s|@PROFILE@|$(WEBAPPS)|" -e "s|@CHROMIUM@|$(CHROMIUM)|" ../ui/pwa/launcher.in > "$(BINDIR)/$(NAME)" && \
	chmod 755 "$(BINDIR)/$(NAME)" && \
	install -m 644 $(NAME).desktop "$(DESKTOPDIR)/$(NAME).desktop" && \
	install -m 644 web/icon.svg "$(ICONDIR)/$(NAME).svg" && \
	echo "Installed $(NAME) web app ($$APP_ID) and launcher $(BINDIR)/$(NAME)"
	$(INSTALL_NOTE)

uninstall:
	"$(AEROGEL)" install-pwa --uninstall --profile "$(WEBAPPS)" --port $(PORT) --browser "$(CHROMIUM)" || true
	-unlink "$(BINDIR)/$(NAME)"
	-unlink "$(DESKTOPDIR)/$(NAME).desktop"
	-unlink "$(ICONDIR)/$(NAME).svg"
	@echo "Uninstalled $(NAME) ($(if $(UNINSTALL_NOTE),$(UNINSTALL_NOTE); )profile kept at $(WEBAPPS))."
