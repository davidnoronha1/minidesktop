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
# The app's own entry in the launcher, and any for one of its actions.
ENTRIES := $(wildcard *.desktop)

PRODUCTION ?= 0
AEROGEL_OPTIMIZE := $(if $(filter 1,$(PRODUCTION)),ReleaseSafe,Debug)

include $(CURDIR)/../common.mk

.PHONY: aerogel-build install uninstall run

aerogel-build: | _md-banner
ifneq ($(SKIP_AEROGEL_BUILD),1)
	$(call md_step,Runtime,aerogel ($(AEROGEL_OPTIMIZE)))
	$(Q)cd $(AEROGEL_SRC) && $(ZIG) build runtime -Doptimize=$(AEROGEL_OPTIMIZE)
endif

install: build aerogel-build | _md-banner
	$(call md_step,Install,$(call md_tilde,$(BINDIR)/$(NAME)) & $(call md_tilde,$(APP_DIR)))
	$(Q)install -Dm755 "$(LAUNCHER)" "$(BINDIR)/$(NAME)"
	$(Q)install -Dm755 "$(DAEMON)" "$(BINDIR)/aerogel-prod"
	$(Q)install -Dm755 "$(PROXY)" "$(BINDIR)/md-layer-proxy"
	$(Q)install -d "$(APP_DIR)"
	$(Q)cp -R dist/. "$(APP_DIR)/"
	$(Q)install -Dm644 -t "$(SHARE)/applications" $(ENTRIES)
	$(Q)install -Dm644 dist/icon.svg "$(SHARE)/icons/hicolor/scalable/apps/$(NAME).svg"
	$(Q)"$(LAUNCHER)" "$(NAME)" --repair-shortcuts "$(SHARE)"
	$(INSTALL_NOTE)
	$(call md_done,$(NAME) installed)

uninstall: | _md-banner
	$(call md_step,Uninstall,$(call md_tilde,$(BINDIR)/$(NAME)) & $(call md_tilde,$(APP_DIR)))
	-$(Q)unlink "$(BINDIR)/$(NAME)"
	$(Q)rm -f $(foreach entry,$(ENTRIES),"$(SHARE)/applications/$(entry)")
	-$(Q)unlink "$(SHARE)/icons/hicolor/scalable/apps/$(NAME).svg"
	$(Q)rm -rf -- "$(APP_DIR)"
	$(call md_done,$(NAME) uninstalled)

run: build aerogel-build | _md-banner
	$(call md_step,Run,$(NAME)$(if $(FILE), $(FILE)))
	$(Q)MD_VIEWER_APP_DIR="$(CURDIR)/dist" AEROGEL="$(DAEMON)" AEROGEL_LAYER_PROXY="$(PROXY)" "$(LAUNCHER)" "$(NAME)" $(if $(FILE),"$(FILE)")
