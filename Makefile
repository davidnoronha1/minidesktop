# All the tools at once. Each folder has the same targets for its own tool, and more.
# PREFIX=... changes where they are installed (default ~/.local).

TOOLS := dialog launch chat bar archive pdf image-viewer font wallpaper
PREFIX ?= $(HOME)/.local

.PHONY: all build test install uninstall clean

all: build

build test: node_modules
	@for tool in $(TOOLS); do $(MAKE) -C $$tool $@ || exit; done

# In a window. TOOLS=bar for only that one.
install: node_modules
	@./install.sh $(TOOLS)

clean:
	@for tool in $(TOOLS); do $(MAKE) -C $$tool $@ || exit; done

# These two are shared, so the tools themselves leave them.
uninstall:
	@for tool in $(TOOLS); do $(MAKE) -C $$tool $@ || exit; done
	rm -f "$(PREFIX)/bin/aerogel-prod" "$(PREFIX)/bin/md-layer-proxy"

node_modules: package.json
	bun install
	@touch $@
