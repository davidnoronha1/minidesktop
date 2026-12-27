ZIG ?= $(HOME)/.local/bin/zig
PRODUCTION ?= 0
OPTIMIZE ?= $(if $(filter 1,$(PRODUCTION)),ReleaseFast,Debug)
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-wallpaper

include ../common.mk

.PHONY: all build watch test run stop install uninstall clean

all: build
	$(call md_done,md-wallpaper built)

build: | _md-banner
	$(call md_step,Build,zig build -Doptimize=$(OPTIMIZE))
	$(Q)$(ZIG) build -Doptimize=$(OPTIMIZE)
	$(call md_done,md-wallpaper built)

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch: | _md-banner
	$(call md_step,Watch,zig build check --watch -fincremental)
	$(Q)$(ZIG) build check --watch -fincremental

test: build | _md-banner
	$(call md_step,Test,zig build test)
	$(Q)$(ZIG) build test
	$(call md_done,md-wallpaper tests passed)

# Over the current wallpaper, in the background until `make stop`. Replaces one already running.
# PX is pixels per cell, FPS generations per second (0: every frame of the screen).
# PRESET=flowers grows a garden instead, of one kind with FLOWER=rose, the same each time with SEED=7.
# STATS=1 prints here what it costs, every second.
run: build stop | _md-banner
	$(call md_step,Run,./$(BIN) (background))
	$(Q)./$(BIN) $(if $(STATS),--stats) $(if $(PX),--px $(PX)) $(if $(FPS),--fps $(FPS)) $(if $(PRESET),--preset $(PRESET)) $(if $(FLOWER),--flower $(FLOWER)) $(if $(SEED),--seed $(SEED)) &
	$(call md_done,md-wallpaper started)

stop: | _md-banner
	$(call md_step,Stop,pkill -x md-wallpaper)
	@pkill -x md-wallpaper || true
	$(call md_done,md-wallpaper stopped)

install: build | _md-banner
	$(call md_step,Install,$(call md_tilde,$(BINDIR)/md-wallpaper))
	$(Q)install -Dm755 $(BIN) $(BINDIR)/md-wallpaper
	$(call md_done,md-wallpaper installed)

uninstall: | _md-banner
	$(call md_step,Uninstall,$(call md_tilde,$(BINDIR)/md-wallpaper))
	$(Q)rm -f $(BINDIR)/md-wallpaper
	$(call md_done,md-wallpaper uninstalled)

clean: | _md-banner
	$(call md_step,Clean,zig-out .zig-cache)
	$(Q)rm -rf zig-out .zig-cache
	$(call md_done,md-wallpaper cleaned)
