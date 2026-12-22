ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-bar
PROXY ?= $(CURDIR)/../wlproxy/zig-out/bin/md-layer-proxy

.PHONY: all build test run install uninstall clean

all: build

build:
	$(ZIG) build -Doptimize=$(OPTIMIZE)

test:
	$(ZIG) build test

run: build
	MD_BAR_PROXY="$(PROXY)" ./$(BIN)

install: build
	install -Dm755 $(BIN) $(BINDIR)/md-bar

uninstall:
	rm -f $(BINDIR)/md-bar

clean:
	rm -rf zig-out .zig-cache
