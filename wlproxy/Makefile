ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
OPTIMIZE ?= small
PREFIX ?= $(HOME)/.local
BINDIR := $(PREFIX)/bin
BIN := zig-out/bin/md-layer-proxy

.PHONY: all build test test-live install uninstall clean

all: build

build:
	$(ZIG) build --release=$(OPTIMIZE)

test:
	$(ZIG) build test

test-live: build
	python3 tests/run_live.py $(CURDIR)/$(BIN) 360x260

install: build
	install -Dm755 $(BIN) $(BINDIR)/md-layer-proxy

uninstall:
	rm -f $(BINDIR)/md-layer-proxy

clean:
	rm -rf zig-out .zig-cache
