ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
GTK ?= true
WEB ?= false
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-dialog

.PHONY: all build install uninstall test test-unit test-integration clean

all: build

build:
	$(ZIG) build -Doptimize=$(OPTIMIZE) -Dgtk=$(GTK) -Dweb=$(WEB)

install: build
	install -Dm755 $(BIN) $(BINDIR)/md-dialog

uninstall:
	rm -f $(BINDIR)/md-dialog

test-unit:
	$(ZIG) build test

test-integration: build
	./tests/integration.sh $(BIN)

test: test-unit test-integration

clean:
	rm -rf zig-out .zig-cache
