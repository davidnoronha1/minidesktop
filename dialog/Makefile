ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-dialog
AEROGEL_SRC := $(CURDIR)/../aerogel
# The shared daemon that opens the windows.
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod

.PHONY: all build build-ui install uninstall run test test-unit test-integration clean watch

all: build

build-ui:
	bun run build

build: build-ui
	$(ZIG) build -Doptimize=$(OPTIMIZE)
	cd $(AEROGEL_SRC) && $(ZIG) build -Doptimize=ReleaseSafe

# aerogel-prod goes next to md-dialog, which is where md-dialog looks for it first.
install: build
	install -Dm755 $(BIN) $(BINDIR)/md-dialog
	install -Dm755 $(DAEMON) $(BINDIR)/aerogel-prod

# aerogel-prod stays: md-bar uses it too.
uninstall:
	rm -f $(BINDIR)/md-dialog

# Shows a sample dialog from this checkout (opens a window).
run: build
	$(MAKE) -C ../wlproxy build
	AEROGEL_LAYER_PROXY="$(CURDIR)/../wlproxy/zig-out/bin/md-layer-proxy" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN) --info --title "md-dialog" \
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
