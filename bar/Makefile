ZIG ?= $(HOME)/.local/bin/zig
PRODUCTION ?= 0
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-bar
AEROGEL_SRC := $(CURDIR)/../aerogel
PROXY ?= $(AEROGEL_SRC)/zig-out/bin/md-layer-proxy
DAEMON := $(AEROGEL_SRC)/zig-out/bin/aerogel-prod

ifeq ($(PRODUCTION),1)
OPTIMIZE ?= ReleaseSmall
AEROGEL_OPTIMIZE := ReleaseSafe
BUILD_FLAGS := -Dproduction=true
BUILD_UI_DEP := build-ui
else
OPTIMIZE ?= Debug
AEROGEL_OPTIMIZE := Debug
BUILD_FLAGS := -Dproduction=false -Ddev-ui-dir=$(CURDIR)/dist
BUILD_UI_DEP := $(if $(wildcard dist/index.html),,build-ui)
endif

# `make reload` serves the page from here.
UI ?= $(CURDIR)/dist

include ../common.mk

.PHONY: all build build-ui test run install reload uninstall clean kbd-rules gpu-rules watch

all: build
	$(call md_done,md-bar built)

build-ui: | _md-banner
	$(call md_step,UI,bun run build)
	$(Q)bun run build
	$(call md_done,md-bar UI built)

build: $(BUILD_UI_DEP) | _md-banner
	$(call md_step,Build,zig build -Doptimize=$(OPTIMIZE))
	$(Q)$(ZIG) build -Doptimize=$(OPTIMIZE) $(BUILD_FLAGS)
ifneq ($(SKIP_AEROGEL_BUILD),1)
	$(call md_step,Runtime,aerogel ($(AEROGEL_OPTIMIZE)))
	$(Q)cd $(AEROGEL_SRC) && $(ZIG) build runtime -Doptimize=$(AEROGEL_OPTIMIZE)
endif
	$(call md_done,md-bar built)

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch: | _md-banner
	$(call md_step,Watch,zig build check --watch -fincremental)
	$(Q)$(ZIG) build check --watch -fincremental

test: | _md-banner
	$(call md_step,Test,zig build test)
	$(Q)$(ZIG) build test
	$(Q)bun test ./tests
	$(call md_done,md-bar tests passed)

run: build | _md-banner
	$(call md_step,Run,./$(BIN))
	$(Q)AEROGEL_LAYER_PROXY="$(PROXY)" AEROGEL_DAEMON="$(DAEMON)" ./$(BIN)

install: build | _md-banner
	$(call md_step,Install,$(call md_tilde,$(BINDIR)) (md-bar, aerogel-prod, md-layer-proxy))
	$(Q)install -Dm755 $(PROXY) $(BINDIR)/md-layer-proxy
	$(Q)install -Dm755 $(BIN) $(BINDIR)/md-bar
	$(Q)install -Dm755 $(DAEMON) $(BINDIR)/aerogel-prod
	$(call md_done,md-bar installed)

# Reopen with a fresh rule. Leave other daemon windows alone.
reload: build-ui install | _md-banner
	$(call md_step,Reload,restart md-bar ($(call md_tilde,$(UI))))
	$(Q)pkill -x md-bar || true
	$(Q)i=0; while pgrep -x md-bar >/dev/null && [ $$i -lt 40 ]; do sleep 0.05; i=$$((i+1)); done
	$(Q)niri msg action spawn -- $(BINDIR)/md-bar --ui $(UI)
	$(call md_done,md-bar reloaded)

# Lets members of the input group set the ASUS keyboard's effects and colour. Run with sudo.
kbd-rules: | _md-banner
	$(call md_step,Kbd,/etc/udev/rules.d/99-md-bar-kbd.rules)
	$(Q)install -Dm644 udev/99-md-bar-kbd.rules /etc/udev/rules.d/99-md-bar-kbd.rules
	$(Q)udevadm control --reload
	$(Q)udevadm trigger --action=add /sys/class/leds/asus::kbd_backlight
	$(call md_done,kbd rules installed)

# Lets members of the video group switch ASUS GPU modes (gpu_mux_mode / dgpu_disable). Run with sudo.
gpu-rules: | _md-banner
	$(call md_step,GPU,/etc/udev/rules.d/99-md-bar-gpu.rules)
	$(Q)install -Dm644 udev/99-md-bar-gpu.rules /etc/udev/rules.d/99-md-bar-gpu.rules
	$(Q)udevadm control --reload
	$(Q)udevadm trigger --action=add /sys/devices/platform/asus-nb-wmi
	$(call md_done,gpu rules installed)

uninstall: | _md-banner
	$(call md_step,Uninstall,$(call md_tilde,$(BINDIR)/md-bar))
	$(Q)rm -f $(BINDIR)/md-bar
	$(call md_done,md-bar uninstalled)

clean: | _md-banner
	$(call md_step,Clean,zig-out .zig-cache dist)
	$(Q)rm -rf zig-out .zig-cache dist
	$(call md_done,md-bar cleaned)
