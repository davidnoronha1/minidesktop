ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
PREFIX ?= $(HOME)/.local
BINDIR = $(PREFIX)/bin
DESKTOPDIR = $(PREFIX)/share/applications
# Runtime state for `make run` lives in one folder, outside the repo.
SAMPLE_DIR ?= $(if $(XDG_DATA_HOME),$(XDG_DATA_HOME),$(HOME)/.local/share)/aerogel/samples
SAMPLE = $(SAMPLE_DIR)/sample.zip
OPTIMIZE ?= ReleaseFast
RAR ?= true

ZIG_FLAGS = -Doptimize=$(OPTIMIZE) -Drar=$(RAR)

.PHONY: all build run test test-unit test-integration install install-tap uninstall clean watch

all: build

build:
	$(ZIG) build $(ZIG_FLAGS)

# Mounts an archive the way double-clicking it does (md-archive open). FILE is the
# archive; without it a small sample zip is written under $(SAMPLE_DIR).
# Unmount with: ./zig-out/bin/md-archive umount <archive-or-mountpoint>
run: build
	@mkdir -p $(SAMPLE_DIR)
	@if [ -n "$(FILE)" ]; then f="$(abspath $(FILE))"; else f="$(SAMPLE)"; fi; \
	if [ -z "$(FILE)" ] && [ ! -f "$$f" ]; then \
		python3 -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],"w"); z.writestr("hello.txt","Hello from make run\n"); z.writestr("folder/notes.txt","Sample archive written by make run.\n"); z.close()' "$$f"; \
	fi; \
	./zig-out/bin/md-archive open "$$f"

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch:
	$(ZIG) build check --watch -fincremental

test: test-unit test-integration

test-unit:
	$(ZIG) build test -Drar=$(RAR)

test-integration: build
	python3 tests/test_integration.py

install: build
	install -d "$(BINDIR)" "$(DESKTOPDIR)"
	install -m 0755 zig-out/bin/md-archive "$(BINDIR)/md-archive"
	install -m 0644 md-archive.desktop "$(DESKTOPDIR)/md-archive.desktop"
	@if command -v update-desktop-database >/dev/null 2>&1; then \
		update-desktop-database "$(DESKTOPDIR)" 2>/dev/null || true; \
	fi
	@echo "Installed md-archive to $(BINDIR)/md-archive and $(DESKTOPDIR)/md-archive.desktop"
	@echo "Default MIME associations were NOT modified."

install-tap:
	@echo "Run the following command to install the thunar-archive-plugin wrapper:"
	@echo "  sudo install -m 0755 $(CURDIR)/md-archive.tap /usr/libexec/thunar-archive-plugin/md-archive.tap"

uninstall:
	rm -f "$(BINDIR)/md-archive"
	rm -f "$(DESKTOPDIR)/md-archive.desktop"
	@if command -v update-desktop-database >/dev/null 2>&1; then \
		update-desktop-database "$(DESKTOPDIR)" 2>/dev/null || true; \
	fi
	@echo "Removed md-archive from $(BINDIR) and $(DESKTOPDIR)"
	@echo "If you installed the .tap script, remove it with:"
	@echo "  sudo rm -f /usr/libexec/thunar-archive-plugin/md-archive.tap"

clean:
	rm -rf zig-out .zig-cache
