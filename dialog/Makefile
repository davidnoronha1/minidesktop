ZIG ?= $(HOME)/.local/bin/zig
OPTIMIZE ?= ReleaseSmall
GTK ?= true
WEB ?= false
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
BIN := zig-out/bin/md-dialog
# Runtime state for `make run` lives in one folder, outside the repo.

.PHONY: all build install uninstall run test test-unit test-integration clean

all: build

build:
	$(ZIG) build -Doptimize=$(OPTIMIZE) -Dgtk=$(GTK) -Dweb=$(WEB)

install: build
	install -Dm755 $(BIN) $(BINDIR)/md-dialog

uninstall:
	rm -f $(BINDIR)/md-dialog

# Shows a sample dialog from this checkout. Writes nothing.
run: build
	./$(BIN) --info --title "md-dialog" \
		--text "Sample dialog from make run. Press OK to close."

test-unit:
	$(ZIG) build test

test-integration: build
	./tests/integration.sh $(BIN)

test: test-unit test-integration

clean:
	rm -rf zig-out .zig-cache
