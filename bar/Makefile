ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-bar
PROXY ?= $(CURDIR)/../wlproxy/zig-out/bin/md-layer-proxy
AEROGEL_SRC := $(CURDIR)/../aerogel
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod

PROXY_DIR := $(CURDIR)/../wlproxy
# The built page files are read from here for live reload.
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
	MD_BAR_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN)

install: build
	$(MAKE) -C $(PROXY_DIR) build
	install -Dm755 $(PROXY_DIR)/zig-out/bin/md-layer-proxy $(BINDIR)/md-layer-proxy
	install -Dm755 $(BIN) $(BINDIR)/md-bar
	install -Dm755 $(DAEMON) $(BINDIR)/aerogel-prod

# Rebuild and restart the running bar. The daemon is restarted too, because the proxy and its
# rules are only read when its browser starts; that closes any other aerogel window.
reload: install
	-pkill -x md-bar
	-$(BINDIR)/aerogel-prod daemon shutdown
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
