ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-bar
AEROGEL_SRC := $(CURDIR)/../aerogel
PROXY ?= $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod

# `make reload` serves the page from here.
UI ?= $(CURDIR)/dist

.PHONY: all build build-ui test run install reload uninstall clean kbd-rules watch

all: build

build-ui:
	bun run build

build: build-ui
	$(ZIG) build -Doptimize=$(OPTIMIZE)
	cd $(AEROGEL_SRC) && $(ZIG) build -Doptimize=ReleaseSafe

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch:
	$(ZIG) build check --watch -fincremental

test:
	$(ZIG) build test

run: build
	AEROGEL_LAYER_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN)

install: build
	install -Dm755 $(PROXY) $(BINDIR)/md-layer-proxy
	install -Dm755 $(BIN) $(BINDIR)/md-bar
	install -Dm755 $(DAEMON) $(BINDIR)/aerogel-prod

# Reopen with a fresh rule. Leave other daemon windows alone.
reload: install
	-pkill -x md-bar
	sleep 1
	niri msg action spawn -- $(BINDIR)/md-bar --ui $(UI)

# Lets members of the input group set the ASUS keyboard's effects and colour. Run with sudo.
kbd-rules:
	install -Dm644 udev/99-md-bar-kbd.rules /etc/udev/rules.d/99-md-bar-kbd.rules
	udevadm control --reload
	udevadm trigger --action=add /sys/class/leds/asus::kbd_backlight

uninstall:
	rm -f $(BINDIR)/md-bar

clean:
	rm -rf zig-out .zig-cache dist
