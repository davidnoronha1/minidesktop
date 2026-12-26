ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
PRODUCTION ?= 0
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-dialog
AEROGEL_SRC := $(CURDIR)/../aerogel
# The shared daemon that opens the windows.
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod
PROXY := $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy

ifeq ($(PRODUCTION),1)
BUILD_FLAGS := -Dproduction=true
BUILD_UI_DEP := build-ui
else
BUILD_FLAGS := -Dproduction=false -Ddev-ui-dir=$(CURDIR)/dist
BUILD_UI_DEP := $(if $(wildcard dist/index.html),,build-ui)
endif

.PHONY: all build build-ui install uninstall run test test-unit test-integration clean watch

all: build

build-ui:
	bun run build

build: $(BUILD_UI_DEP)
	$(ZIG) build -Doptimize=$(OPTIMIZE) $(BUILD_FLAGS)
	cd $(AEROGEL_SRC) && $(ZIG) build -Doptimize=ReleaseSafe

# aerogel-prod and md-layer-proxy go next to md-dialog, which is where it looks for them first.
install: build
	install -Dm755 $(BIN) $(BINDIR)/md-dialog
	install -Dm755 $(DAEMON) $(BINDIR)/aerogel-prod
	install -Dm755 $(PROXY) $(BINDIR)/md-layer-proxy

# Those two stay: md-bar uses them too.
uninstall:
	rm -f $(BINDIR)/md-dialog

# Shows a sample dialog from this checkout (opens a window).
run: build
	AEROGEL_LAYER_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN) --info --title "md-dialog" \
		--text "Sample dialog from make run. Press OK to close."

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch:
	$(ZIG) build check --watch -fincremental

test-unit:
	$(ZIG) build test

# Headless: a daemon of its own in a temporary directory, and headless Chromium.
test-integration: build
	AEROGEL_DAEMON="$(DAEMON)" ./tests/integration.sh $(BIN)

test: test-unit test-integration

clean:
	rm -rf zig-out .zig-cache dist
