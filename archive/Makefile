ZIG ?= $(shell command -v zig 2>/dev/null || echo $(HOME)/.local/bin/zig)
PREFIX ?= $(HOME)/.local
BINDIR = $(PREFIX)/bin
DESKTOPDIR = $(PREFIX)/share/applications
MIME_TYPES = $(subst ;, ,$(shell sed -n 's/^MimeType=//p' md-archive.desktop))
MIMEAPPS = $(or $(XDG_CONFIG_HOME),$(HOME)/.config)/mimeapps.list
TAPDIR ?= /usr/libexec/thunar-archive-plugin
SUDO ?= $(if $(shell test -w "$(TAPDIR)" && echo y),,sudo)
# Runtime state for `make run` lives in one folder, outside the repo.
SAMPLE_DIR ?= $(if $(XDG_DATA_HOME),$(XDG_DATA_HOME),$(HOME)/.local/share)/aerogel/samples
SAMPLE = $(SAMPLE_DIR)/sample.zip
PRODUCTION ?= 0
OPTIMIZE ?= $(if $(filter 1,$(PRODUCTION)),ReleaseFast,Debug)
RAR ?= true

ZIG_FLAGS = -Doptimize=$(OPTIMIZE) -Drar=$(RAR)

include ../common.mk

.PHONY: all build run test test-unit test-integration install uninstall clean watch

all: build
	$(call md_done,md-archive built)

build: | _md-banner
	$(call md_step,Build,zig build -Doptimize=$(OPTIMIZE) -Drar=$(RAR))
	$(Q)$(ZIG) build $(ZIG_FLAGS)
	$(call md_done,md-archive built)

# Mounts an archive the way double-clicking it does (md-archive open). FILE is the
# archive; without it a small sample zip is written under $(SAMPLE_DIR).
# Unmount with: ./zig-out/bin/md-archive umount <archive-or-mountpoint>
run: build | _md-banner
	$(call md_step,Run,md-archive open $(if $(FILE),$(call md_tilde,$(FILE)),sample.zip))
	@mkdir -p $(SAMPLE_DIR)
	@if [ -n "$(FILE)" ]; then f="$(abspath $(FILE))"; else f="$(SAMPLE)"; fi; \
	if [ -z "$(FILE)" ] && [ ! -f "$$f" ]; then \
		python3 -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],"w"); z.writestr("hello.txt","Hello from make run\n"); z.writestr("folder/notes.txt","Sample archive written by make run.\n"); z.close()' "$$f"; \
	fi; \
	./zig-out/bin/md-archive open "$$f"

# Shows compile errors as you save, in milliseconds. Does not update zig-out: run make build for that.
watch: | _md-banner
	$(call md_step,Watch,zig build check --watch -fincremental)
	$(Q)$(ZIG) build check --watch -fincremental

test: test-unit test-integration | _md-banner
	$(call md_done,md-archive tests passed)

test-unit: | _md-banner
	$(call md_step,Test,zig build test -Drar=$(RAR))
	$(Q)$(ZIG) build test -Drar=$(RAR)
	$(call md_done,md-archive unit tests passed)

test-integration: build | _md-banner
	$(call md_step,E2E,tests/test_integration.py && tests/test_write.py)
	$(Q)python3 tests/test_integration.py
	$(Q)python3 tests/test_write.py
	$(call md_done,md-archive integration tests passed)

# Installs for this user and registers with Thunar: archives open with md-archive, and the
# archive plugin's Create Archive and Extract entries use it. The plugin only looks in a system
# folder, so that one file needs sudo (which asks only when the file is new or has changed).
install: build | _md-banner
	$(call md_step,Install,$(call md_tilde,$(BINDIR)/md-archive) & desktop integration)
	$(Q)install -d "$(BINDIR)" "$(DESKTOPDIR)"
	$(Q)install -m 0755 zig-out/bin/md-archive "$(BINDIR)/md-archive"
	$(Q)sed "s|^Exec=md-archive|Exec=$(BINDIR)/md-archive|" md-archive.desktop > "$(DESKTOPDIR)/md-archive.desktop"
	-$(Q)update-desktop-database "$(DESKTOPDIR)"
	$(Q)xdg-mime default md-archive.desktop $(MIME_TYPES)
	@if [ ! -d "$(TAPDIR)" ]; then echo "thunar-archive-plugin is not installed, so Thunar has no Create Archive and Extract entries."; \
	elif ! cmp -s md-archive.tap "$(TAPDIR)/md-archive.tap"; then \
		$(SUDO) install -m 0755 md-archive.tap "$(TAPDIR)/md-archive.tap" || \
		echo "Not installed: $(TAPDIR)/md-archive.tap. Run make install again for Thunar's Create Archive and Extract entries."; \
	fi
	$(call md_done,md-archive installed)

# The archive types go back to the next application that handles them.
uninstall: | _md-banner
	$(call md_step,Uninstall,$(call md_tilde,$(BINDIR)/md-archive) & desktop integration)
	$(Q)rm -f "$(BINDIR)/md-archive" "$(DESKTOPDIR)/md-archive.desktop"
	-$(Q)update-desktop-database "$(DESKTOPDIR)"
	@if [ -f "$(MIMEAPPS)" ]; then \
		sed -i --follow-symlinks -e '/=md-archive\.desktop;*$$/d' -e 's/md-archive\.desktop;//' "$(MIMEAPPS)"; \
	fi
	@if [ -e "$(TAPDIR)/md-archive.tap" ]; then $(SUDO) rm -f "$(TAPDIR)/md-archive.tap"; fi
	$(call md_done,md-archive uninstalled)

clean: | _md-banner
	$(call md_step,Clean,zig-out .zig-cache)
	$(Q)rm -rf zig-out .zig-cache
	$(call md_done,md-archive cleaned)
