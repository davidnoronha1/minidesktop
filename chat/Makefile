ZIG ?= $(HOME)/.local/bin/zig
PRODUCTION ?= 0
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
SHARE := $(PREFIX)/share
BIN := zig-out/bin/md-chat
AEROGEL_SRC := $(CURDIR)/../aerogel
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod
PROXY := $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy

ifeq ($(PRODUCTION),1)
OPTIMIZE ?= ReleaseSmall
BUILD_FLAGS := -Dproduction=true
BUILD_UI_DEP := build-ui
else
OPTIMIZE ?= Debug
BUILD_FLAGS := -Dproduction=false -Ddev-ui-dir=$(CURDIR)/dist
BUILD_UI_DEP := $(if $(wildcard dist/index.html),,build-ui)
endif

include ../common.mk

.PHONY: all build build-ui install uninstall run reload test clean watch

all: build
	$(call md_done,md-chat built)

build-ui: | _md-banner
	$(call md_step,UI,bun run build)
	$(Q)bun run build
	$(call md_done,md-chat UI built)

build: $(BUILD_UI_DEP) | _md-banner
	$(call md_step,Build,zig build -Doptimize=$(OPTIMIZE))
	$(Q)$(ZIG) build -Doptimize=$(OPTIMIZE) $(BUILD_FLAGS)
	$(call md_done,md-chat built)

install: build | _md-banner
	$(call md_step,Install,$(call md_tilde,$(BINDIR)/md-chat))
	$(Q)install -Dm755 $(BIN) $(BINDIR)/md-chat
	$(Q)install -Dm644 md-chat.desktop "$(SHARE)/applications/md-chat.desktop"
	$(Q)install -Dm644 icon.svg "$(SHARE)/icons/hicolor/scalable/apps/md-chat.svg"
	$(call md_done,md-chat installed)

uninstall: | _md-banner
	$(call md_step,Uninstall,$(call md_tilde,$(BINDIR)/md-chat))
	$(Q)rm -f $(BINDIR)/md-chat "$(SHARE)/applications/md-chat.desktop" "$(SHARE)/icons/hicolor/scalable/apps/md-chat.svg"
	$(call md_done,md-chat uninstalled)

run: build | _md-banner
	$(call md_step,Run,./$(BIN))
	$(Q)AEROGEL_LAYER_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN)

reload: build-ui install | _md-banner
	$(call md_step,Reload,stop md-chat (next launch uses new build))
	$(Q)pkill -x md-chat || true
	$(call md_done,md-chat reloaded)

watch: | _md-banner
	$(call md_step,Watch,zig build check --watch -fincremental)
	$(Q)$(ZIG) build check --watch -fincremental

test: build-ui | _md-banner
	$(call md_step,Test,zig build test)
	$(Q)$(ZIG) build test
	$(call md_done,md-chat tests passed)

clean: | _md-banner
	$(call md_step,Clean,zig-out .zig-cache dist)
	$(Q)rm -rf zig-out .zig-cache dist
	$(call md_done,md-chat cleaned)
