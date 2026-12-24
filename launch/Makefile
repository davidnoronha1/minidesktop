ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-launch
AEROGEL_SRC := $(CURDIR)/../aerogel
# The shared daemon that opens the windows.
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod
PROXY := $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy

.PHONY: all build build-ui install uninstall run test test-unit test-integration clean watch

all: build

build-ui:
	bun run build

build: build-ui
	$(ZIG) build -Doptimize=$(OPTIMIZE)
	cd $(AEROGEL_SRC) && $(ZIG) build -Doptimize=ReleaseSafe

# aerogel-prod and md-layer-proxy go next to md-launch, which is where it looks for them first.
install: build
	install -Dm755 $(BIN) $(BINDIR)/md-launch
	install -Dm755 $(DAEMON) $(BINDIR)/aerogel-prod
	install -Dm755 $(PROXY) $(BINDIR)/md-layer-proxy

# Those two stay: md-bar uses them too.
uninstall:
	rm -f $(BINDIR)/md-launch

# From this checkout (opens a window).
run: build
	AEROGEL_LAYER_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN)

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch:
	$(ZIG) build check --watch -fincremental

# Zig embeds the page, so it has to be there to compile.
test-unit: build-ui
	$(ZIG) build test
	bun run test

# Headless: a daemon of its own in a temporary directory, and headless Chromium.
test-integration: build
	AEROGEL_DAEMON="$(DAEMON)" python3 tests/e2e.py $(BIN)

test: test-unit test-integration

clean:
	rm -rf zig-out .zig-cache dist
