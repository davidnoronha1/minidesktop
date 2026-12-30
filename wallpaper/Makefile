ZIG ?= $(HOME)/.local/bin/zig
PRODUCTION ?= 0
OPTIMIZE ?= $(if $(filter 1,$(PRODUCTION)),ReleaseFast,Debug)
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-wallpaper
SHARE := $(PREFIX)/share

include ../common.mk

.PHONY: all build watch test run stop install uninstall clean

all: build
	$(call md_done,md-wallpaper built)

build: | _md-banner
	$(call md_step,Build,zig build install -Doptimize=$(OPTIMIZE))
	$(Q)for header in EGL/egl.h GLES3/gl3.h gbm.h; do [ -e /usr/include/$$header ] || \
		{ echo "md-wallpaper needs $$header to build, on Void in libglvnd-devel and libgbm-devel" >&2; exit 1; }; done
	$(Q)$(ZIG) build install -Doptimize=$(OPTIMIZE)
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
# A still picture, or with LIVE=1 one that moves. Of Life, at FPS generations per second (0: every frame of the screen).
# PRESET=flowers grows a garden instead, of one kind with FLOWER=rose, the same each time with SEED=7.
# SPACING is how far apart its flowers are in percent, 100 for close together.
# WALL=my.wall shows that file, and IMAGE=photo.ppm an image.
# HOLE is the radius of the one around the mouse in pixels, 0 for none. Only with LIVE=1.
# SHADER_FILE=shaders/life.frag draws with a shader.
# STATS=1 prints here what it costs, every second.
run: build stop | _md-banner
	$(call md_step,Run,./$(BIN) (background))
	$(Q)./$(BIN) $(WALL) $(if $(LIVE),--live) $(if $(STATS),--stats) $(if $(IMAGE),--image $(IMAGE)) $(if $(FPS),--fps $(FPS)) $(if $(HOLE),--hole $(HOLE)) $(if $(PRESET),--preset $(PRESET)) $(if $(FLOWER),--flower $(FLOWER)) $(if $(SPACING),--spacing $(SPACING)) $(if $(SEED),--seed $(SEED)) $(if $(SHADER_FILE),--shader $(SHADER_FILE)) &
	$(call md_done,md-wallpaper started)

stop: | _md-banner
	$(call md_step,Stop,pkill md-wallpaper)
	@pkill '^md-wallpaper' || true
	$(call md_done,md-wallpaper stopped)

install: build | _md-banner
	$(call md_step,Install,$(call md_tilde,$(BINDIR)/md-wallpaper))
	$(Q)install -Dm755 -t $(BINDIR) $(BIN)
	$(Q)install -Dm644 -t $(SHARE)/applications md-wallpaper.desktop
	$(call md_done,md-wallpaper installed)

uninstall: | _md-banner
	$(call md_step,Uninstall,$(call md_tilde,$(BINDIR)/md-wallpaper))
	$(Q)rm -f $(BINDIR)/md-wallpaper $(SHARE)/applications/md-wallpaper.desktop
	$(call md_done,md-wallpaper uninstalled)

clean: | _md-banner
	$(call md_step,Clean,zig-out .zig-cache)
	$(Q)rm -rf zig-out .zig-cache
	$(call md_done,md-wallpaper cleaned)
