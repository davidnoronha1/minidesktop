# All the tools at once. Each folder has the same targets for its own tool, and more.
# PREFIX=... changes where they are installed (default ~/.local).

TOOLS := dialog launch chat bar archive pdf image-viewer font record wallpaper lock
PREFIX ?= $(HOME)/.local
PRODUCTION ?= 0
ZIG ?= $(HOME)/.local/bin/zig
AEROGEL_OPTIMIZE := $(if $(filter 1,$(PRODUCTION)),ReleaseSafe,Debug)
MD_NAME := minidesktop

include common.mk

.PHONY: all build test test-shared install uninstall clean aerogel-runtime $(addprefix build-,$(TOOLS)) $(addprefix test-,$(TOOLS)) $(addprefix clean-,$(TOOLS)) $(addprefix uninstall-,$(TOOLS))

all: build
	$(call md_done,all tools built)

aerogel-runtime: | _md-banner
	$(call md_step,Runtime,aerogel ($(AEROGEL_OPTIMIZE)))
	$(Q)cd aerogel && $(ZIG) build runtime -Doptimize=$(AEROGEL_OPTIMIZE)

$(addprefix build-,$(TOOLS)): build-%: node_modules aerogel-runtime | _md-banner
	$(Q)$(MAKE) -C $* build PRODUCTION=$(PRODUCTION) SKIP_AEROGEL_BUILD=1

$(addprefix test-,$(TOOLS)): test-%: node_modules | _md-banner
	$(Q)$(MAKE) -C $* test PRODUCTION=$(PRODUCTION) SKIP_AEROGEL_BUILD=1

$(addprefix clean-,$(TOOLS)): clean-%: | _md-banner
	$(Q)$(MAKE) -C $* clean

$(addprefix uninstall-,$(TOOLS)): uninstall-%: | _md-banner
	$(Q)$(MAKE) -C $* uninstall

build: $(addprefix build-,$(TOOLS)) | _md-banner
	$(call md_done,all tools built)

test-shared: node_modules | _md-banner
	$(call md_step,Test,md-shared)
	$(Q)cd md-shared && $(ZIG) build test
	$(Q)bun test ./md-shared/tests

test: test-shared $(addprefix test-,$(TOOLS)) | _md-banner
	$(call md_done,all tests passed)

# In a window. TOOLS=bar for only that one.
install: node_modules | _md-banner
	$(call md_step,Install,$(TOOLS))
	@./install.sh $(TOOLS)
	$(call md_done,install finished)

clean: $(addprefix clean-,$(TOOLS)) | _md-banner
	$(call md_done,all tools cleaned)

# These two are shared, so the tools themselves leave them.
uninstall: $(addprefix uninstall-,$(TOOLS)) | _md-banner
	$(call md_step,Uninstall,shared runtime from $(call md_tilde,$(PREFIX)/bin))
	$(Q)rm -f "$(PREFIX)/bin/aerogel-prod" "$(PREFIX)/bin/md-layer-proxy"
	$(call md_done,all tools uninstalled)

node_modules: package.json | _md-banner
	$(call md_step,Deps,bun install)
	$(Q)bun install
	@touch $@
