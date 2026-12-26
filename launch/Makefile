ZIG ?= $(HOME)/.local/bin/zig
PRODUCTION ?= 0
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-launch
AEROGEL_SRC := $(CURDIR)/../aerogel
# The shared daemon that opens the windows.
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod
PROXY := $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy

ifeq ($(PRODUCTION),1)
OPTIMIZE ?= ReleaseSmall
AEROGEL_OPTIMIZE := ReleaseSafe
BUILD_FLAGS := -Dproduction=true
BUILD_UI_DEP := build-ui
else
OPTIMIZE ?= Debug
AEROGEL_OPTIMIZE := Debug
BUILD_FLAGS := -Dproduction=false -Ddev-ui-dir=$(CURDIR)/dist
BUILD_UI_DEP := $(if $(wildcard dist/index.html),,build-ui)
endif

include ../common.mk

.PHONY: all build build-ui install uninstall run reload test test-unit test-integration clean watch

all: build
	$(call md_done,md-launch built)

build-ui: | _md-banner
	$(call md_step,UI,bun run build)
	$(Q)bun run build
	$(call md_done,md-launch UI built)

build: $(BUILD_UI_DEP) | _md-banner
	$(call md_step,Build,zig build -Doptimize=$(OPTIMIZE))
	$(Q)$(ZIG) build -Doptimize=$(OPTIMIZE) $(BUILD_FLAGS)
ifneq ($(SKIP_AEROGEL_BUILD),1)
	$(call md_step,Runtime,aerogel ($(AEROGEL_OPTIMIZE)))
	$(Q)cd $(AEROGEL_SRC) && $(ZIG) build runtime -Doptimize=$(AEROGEL_OPTIMIZE)
endif
	$(call md_done,md-launch built)

# aerogel-prod and md-layer-proxy go next to md-launch, which is where it looks for them first.
install: build | _md-banner
	$(call md_step,Install,$(call md_tilde,$(BINDIR)) (md-launch, aerogel-prod, md-layer-proxy))
	$(Q)install -Dm755 $(BIN) $(BINDIR)/md-launch
	$(Q)install -Dm755 $(DAEMON) $(BINDIR)/aerogel-prod
	$(Q)install -Dm755 $(PROXY) $(BINDIR)/md-layer-proxy
	$(call md_done,md-launch installed)

# Those two stay: md-bar uses them too.
uninstall: | _md-banner
	$(call md_step,Uninstall,$(call md_tilde,$(BINDIR)/md-launch))
	$(Q)rm -f $(BINDIR)/md-launch
	$(call md_done,md-launch uninstalled)

# From this checkout (opens a window).
run: build | _md-banner
	$(call md_step,Run,./$(BIN))
	$(Q)AEROGEL_LAYER_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN)

# Rebuild UI + install, closing any open md-launch so the next launch uses the new build.
reload: build-ui install | _md-banner
	$(call md_step,Reload,stop md-launch (next launch uses new build))
	$(Q)pkill -x md-launch || true
	$(call md_done,md-launch reloaded)

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch: | _md-banner
	$(call md_step,Watch,zig build check --watch -fincremental)
	$(Q)$(ZIG) build check --watch -fincremental

test-unit: | _md-banner
	$(call md_step,Test,zig build test && bun run test)
	$(Q)$(ZIG) build test
	$(Q)bun run test
	$(call md_done,md-launch unit tests passed)

# Headless: a daemon of its own in a temporary directory, and headless Chromium.
test-integration: build | _md-banner
	$(call md_step,E2E,python3 tests/e2e.py)
	$(Q)AEROGEL_DAEMON="$(DAEMON)" python3 tests/e2e.py $(BIN)
	$(call md_done,md-launch integration tests passed)

test: test-unit test-integration | _md-banner
	$(call md_done,md-launch tests passed)

clean: | _md-banner
	$(call md_step,Clean,zig-out .zig-cache dist)
	$(Q)rm -rf zig-out .zig-cache dist
	$(call md_done,md-launch cleaned)
