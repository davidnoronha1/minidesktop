ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
PRODUCTION ?= 0
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-chat
AEROGEL_SRC := $(CURDIR)/../aerogel
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod
PROXY := $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy

ifeq ($(PRODUCTION),1)
BUILD_FLAGS := -Dproduction=true
BUILD_UI_DEP := build-ui
else
BUILD_FLAGS := -Dproduction=false -Ddev-ui-dir=$(CURDIR)/dist
BUILD_UI_DEP := $(if $(wildcard dist/index.html),,build-ui)
endif

.PHONY: all build build-ui install uninstall run reload test clean watch

all: build

build-ui:
	bun run build

build: $(BUILD_UI_DEP)
	$(ZIG) build -Doptimize=$(OPTIMIZE) $(BUILD_FLAGS)

install: build
	install -Dm755 $(BIN) $(BINDIR)/md-chat

uninstall:
	rm -f $(BINDIR)/md-chat

run: build
	AEROGEL_LAYER_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN)

reload: install
	pkill -x md-chat || true

watch:
	$(ZIG) build check --watch -fincremental

test: build-ui
	$(ZIG) build test

clean:
	rm -rf zig-out .zig-cache dist
