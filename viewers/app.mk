# Shared by the daemon-hosted viewers.
PREFIX ?= $(HOME)/.local
BINDIR := $(PREFIX)/bin
SHARE := $(PREFIX)/share
APP_DIR := $(SHARE)/$(NAME)
ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
PYTHON ?= python3
FILE ?=

VIEWERS := $(CURDIR)/../viewers
AEROGEL_SRC := $(CURDIR)/../aerogel
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod
PROXY := $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy
LAUNCHER := $(VIEWERS)/launch.sh

.PHONY: aerogel-build install uninstall run

aerogel-build:
	cd $(AEROGEL_SRC) && $(ZIG) build -Doptimize=ReleaseSafe

install: build aerogel-build
	install -Dm755 "$(LAUNCHER)" "$(BINDIR)/$(NAME)"
	install -Dm755 "$(DAEMON)" "$(BINDIR)/aerogel-prod"
	install -Dm755 "$(PROXY)" "$(BINDIR)/md-layer-proxy"
	install -d "$(APP_DIR)"
	cp -R dist/. "$(APP_DIR)/"
	install -Dm644 "$(NAME).desktop" "$(SHARE)/applications/$(NAME).desktop"
	install -Dm644 dist/icon.svg "$(SHARE)/icons/hicolor/scalable/apps/$(NAME).svg"
	"$(LAUNCHER)" "$(NAME)" --repair-shortcuts "$(SHARE)"
	$(INSTALL_NOTE)

uninstall:
	-unlink "$(BINDIR)/$(NAME)"
	-unlink "$(SHARE)/applications/$(NAME).desktop"
	-unlink "$(SHARE)/icons/hicolor/scalable/apps/$(NAME).svg"
	rm -rf -- "$(APP_DIR)"

run: build aerogel-build
	MD_VIEWER_APP_DIR="$(CURDIR)/dist" AEROGEL="$(DAEMON)" AEROGEL_LAYER_PROXY="$(PROXY)" "$(LAUNCHER)" "$(NAME)" $(if $(FILE),"$(FILE)")
