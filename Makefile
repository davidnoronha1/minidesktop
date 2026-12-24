# All the tools at once. Each folder has the same targets for its own tool, and more.
# PREFIX=... changes where they are installed (default ~/.local).

TOOLS := dialog launch bar archive pdf wallpaper
PREFIX ?= $(HOME)/.local

.PHONY: all build test install uninstall clean

all: build

build test install: node_modules
	@for tool in $(TOOLS); do $(MAKE) -C $$tool $@ || exit; done

clean:
	@for tool in $(TOOLS); do $(MAKE) -C $$tool $@ || exit; done

# These two are shared, so the tools themselves leave them.
uninstall:
	@for tool in $(TOOLS); do $(MAKE) -C $$tool $@ || exit; done
	rm -f "$(PREFIX)/bin/aerogel-prod" "$(PREFIX)/bin/md-layer-proxy"

node_modules: package.json
	bun install
	@touch $@
