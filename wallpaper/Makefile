ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseFast
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-wallpaper

.PHONY: all build watch test run install uninstall clean

all: build

build:
	$(ZIG) build -Doptimize=$(OPTIMIZE)

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch:
	$(ZIG) build check --watch -fincremental

test: build
	$(ZIG) build test

# Over the current wallpaper until Ctrl+C, printing what it costs.
# PX is pixels per cell, FPS generations per second (0: every frame of the screen).
run: build
	./$(BIN) --stats $(if $(PX),--px $(PX)) $(if $(FPS),--fps $(FPS))

install: build
	install -Dm755 $(BIN) $(BINDIR)/md-wallpaper

uninstall:
	rm -f $(BINDIR)/md-wallpaper

clean:
	rm -rf zig-out .zig-cache
