ZIG ?= $(HOME)/.local/bin/zig
PRODUCTION ?= 0
OPTIMIZE ?= $(if $(filter 1,$(PRODUCTION)),ReleaseFast,Debug)
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-wallpaper
SHARE := $(PREFIX)/share
# The page of its window, and what that needs.
APP_DIR := $(SHARE)/md-wallpaper
AEROGEL_SRC := $(CURDIR)/../aerogel
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod
PROXY := $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy
PYTHON ?= python3

include ../common.mk

.PHONY: all build aerogel-build watch test run stop install uninstall clean

all: build
	$(call md_done,md-wallpaper built)

build: | _md-banner
	$(call md_step,Build,zig build install -Doptimize=$(OPTIMIZE))
	$(Q)for header in EGL/egl.h GLES3/gl3.h gbm.h; do [ -e /usr/include/$$header ] || \
		{ echo "md-wallpaper needs $$header to build, on Void in libglvnd-devel and libgbm-devel" >&2; exit 1; }; done
	$(Q)$(ZIG) build install -Doptimize=$(OPTIMIZE)
	$(Q)cd window && bun run build
	$(Q)cp zig-out/lib/libmd-wallpaper-window.so ../viewers/launch.sh window/dist/
	$(call md_done,md-wallpaper built)

aerogel-build: | _md-banner
ifneq ($(SKIP_AEROGEL_BUILD),1)
	$(call md_step,Runtime,aerogel)
	$(Q)cd $(AEROGEL_SRC) && $(ZIG) build runtime -Doptimize=$(if $(filter 1,$(PRODUCTION)),ReleaseSafe,Debug)
endif

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch: | _md-banner
	$(call md_step,Watch,zig build check --watch -fincremental)
	$(Q)$(ZIG) build check --watch -fincremental

test: build aerogel-build | _md-banner
	$(call md_step,Test,zig build test && window/test.py)
	$(Q)$(ZIG) build test
	$(Q)cd window && bun run typecheck
	$(Q)AEROGEL_DAEMON="$(DAEMON)" $(PYTHON) window/test.py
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

install: build aerogel-build | _md-banner
	$(call md_step,Install,$(call md_tilde,$(BINDIR)/md-wallpaper))
	$(Q)install -Dm755 -t $(BINDIR) $(BIN) "$(DAEMON)" "$(PROXY)"
	$(Q)install -d "$(APP_DIR)"
	$(Q)cp -R window/dist/. "$(APP_DIR)/"
	$(Q)install -Dm644 -t $(SHARE)/applications md-wallpaper.desktop
	$(Q)install -Dm644 window/public/icon.svg "$(SHARE)/icons/hicolor/scalable/apps/md-wallpaper.svg"
	$(Q)"$(APP_DIR)/launch.sh" md-wallpaper --remove-shortcuts "$(SHARE)"
	$(call md_done,md-wallpaper installed)

uninstall: | _md-banner
	$(call md_step,Uninstall,$(call md_tilde,$(BINDIR)/md-wallpaper))
	$(Q)rm -f $(BINDIR)/md-wallpaper $(SHARE)/applications/md-wallpaper.desktop "$(SHARE)/icons/hicolor/scalable/apps/md-wallpaper.svg"
	$(Q)rm -rf -- "$(APP_DIR)"
	$(call md_done,md-wallpaper uninstalled)

clean: | _md-banner
	$(call md_step,Clean,zig-out .zig-cache window/dist)
	$(Q)rm -rf zig-out .zig-cache window/dist
	$(call md_done,md-wallpaper cleaned)
