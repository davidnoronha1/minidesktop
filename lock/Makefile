PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
ZIG ?= $(HOME)/.local/bin/zig
PRODUCTION ?= 0
OPTIMIZE ?= $(if $(filter 1,$(PRODUCTION)),ReleaseSafe,Debug)
BIN := zig-out/bin/md-lock
FLAGS := -Doptimize=$(OPTIMIZE)
include ../common.mk

.PHONY: all build preview test install reload uninstall clean
all: build

build: dist/inter.woff2 | _md-banner
	$(call md_step,Build,native Wayland locker)
	$(Q)$(ZIG) build $(FLAGS)
	$(call md_done,md-lock built)

INTER := ../node_modules/@fontsource-variable/inter
$(INTER)/files/inter-latin-wght-normal.woff2:
	$(Q)cd .. && bun install

dist/inter.woff2: $(INTER)/files/inter-latin-wght-normal.woff2
	$(Q)install -Dm644 $< $@

preview: dist/inter.woff2
	$(Q)$(ZIG) build preview $(FLAGS)
	$(call md_done,see lock/dist/preview.png)

test: dist/inter.woff2 | _md-banner
	$(call md_step,Test,private compositor and mock PAM)
	$(Q)$(ZIG) build test $(FLAGS)
	$(call md_done,md-lock tests passed)

install: build
	$(call md_step,Install,$(call md_tilde,$(BINDIR)/md-lock))
	$(Q)install -Dm644 "$(INTER)/LICENSE" "$(PREFIX)/share/licenses/md-lock/Inter.txt"
	$(Q)install -Dm755 $(BIN) "$(BINDIR)/md-lock"

# A running locker stays locked; the new build is used by the next lock.
reload: install | _md-banner
	$(call md_step,Reload,next lock uses $(call md_tilde,$(BINDIR)/md-lock))
	@if pgrep -x md-lock >/dev/null; then echo "md-lock is running; leaving it locked"; fi
	$(call md_done,md-lock reloaded)

uninstall: | _md-banner
	$(Q)rm -f "$(BINDIR)/md-lock" "$(PREFIX)/share/md-lock/night.png" "$(PREFIX)/share/licenses/md-lock/Inter.txt"
	$(call md_done,md-lock uninstalled)

clean: | _md-banner
	$(Q)rm -rf dist zig-out .zig-cache
	$(call md_done,md-lock cleaned)
