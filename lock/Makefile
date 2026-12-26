PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
ZIG ?= $(HOME)/.local/bin/zig
PRODUCTION ?= 0
OPTIMIZE ?= $(if $(filter 1,$(PRODUCTION)),ReleaseSafe,Debug)
BIN := zig-out/bin/md-lock
# Also support systems with just the runtime packages, like the Void desktop.
lib = $(shell $(CC) -print-file-name=lib$(1).so.$(2))
FLAGS = -O$(OPTIMIZE) -lc $(call lib,cairo,2) $(call lib,xkbcommon,0) \
        --dep wayland -Mroot=main.zig --dep layer -Mwayland=../aerogel/wlproxy/src/wayland.zig -Mlayer=../aerogel/src-zig/protocol/layer.zig
include ../common.mk

.PHONY: all build test install uninstall clean
all: build

build: dist/night.png | _md-banner
	$(call md_step,Build,native Wayland locker)
	$(Q)mkdir -p zig-out/bin
	$(Q)$(ZIG) build-exe $(call lib,pam,0) $(FLAGS) -femit-bin=$(BIN)
	$(call md_done,md-lock built)

dist/night.png: night.svg
	$(Q)mkdir -p dist
	$(Q)gdk-pixbuf-thumbnailer -s 2560 $< $@

test: build
	$(call md_step,Test,private compositor and mock PAM)
	$(Q)set -e; tmp=$$(mktemp -d); trap 'rm -f "$$tmp/mock-lock"; rmdir "$$tmp"' EXIT; \
	    $(ZIG) build-exe tests/pam.c $(FLAGS) -femit-bin="$$tmp/mock-lock"; \
	    python3 test.py "$$tmp/mock-lock"
	$(call md_done,md-lock tests passed)

install: build
	$(call md_step,Install,$(call md_tilde,$(BINDIR)/md-lock))
	$(Q)install -Dm755 $(BIN) "$(BINDIR)/md-lock"

uninstall: | _md-banner
	$(Q)rm -f "$(BINDIR)/md-lock" "$(PREFIX)/share/md-lock/night.png"
	$(call md_done,md-lock uninstalled)

clean: | _md-banner
	$(Q)rm -rf dist zig-out .zig-cache
	$(call md_done,md-lock cleaned)
