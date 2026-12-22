ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-bar
PROXY ?= $(CURDIR)/../wlproxy/zig-out/bin/md-layer-proxy
AEROGEL_SRC := $(CURDIR)/../aerogel
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod

.PHONY: all build test run install uninstall clean

all: build

build:
	$(ZIG) build -Doptimize=$(OPTIMIZE)
	cd $(AEROGEL_SRC) && $(ZIG) build -Doptimize=ReleaseSafe

test:
	$(ZIG) build test

run: build
	MD_BAR_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN)

install: build
	install -Dm755 $(BIN) $(BINDIR)/md-bar
	install -Dm755 $(DAEMON) $(BINDIR)/aerogel-prod

uninstall:
	rm -f $(BINDIR)/md-bar

clean:
	rm -rf zig-out .zig-cache
