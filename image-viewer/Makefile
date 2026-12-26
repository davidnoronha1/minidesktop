NAME := md-image-viewer
WEB_FILES := screen.js imageinfo.js tiff.js tiff-worker.js layouts.js

# Older installs used md-wallpaper for this viewer. Preserve that command
# until the native wallpaper program is installed, and migrate the menu ID.
define INSTALL_NOTE
@if grep -Eq '^    (md-pdf\|md-wallpaper\) ;;|md-wallpaper\) name=md-image-viewer ;;)' "$(BINDIR)/md-wallpaper" 2>/dev/null; then \
    ln -sfn md-image-viewer "$(BINDIR)/md-wallpaper"; \
fi
@if grep -qx 'GenericName=Image Viewer' "$(SHARE)/applications/md-wallpaper.desktop" 2>/dev/null; then \
    sed -i 's/^Exec=md-wallpaper %F$$/Exec=md-image-viewer %F\nNoDisplay=true/' "$(SHARE)/applications/md-wallpaper.desktop"; \
fi
endef

.PHONY: all build dist testdata test e2e clean

all: build
	$(call md_done,$(NAME) built)

build: dist | _md-banner
	$(call md_done,$(NAME) built)

dist: | _md-banner
	$(call md_step,Build,bun run build & copy web assets)
	$(Q)bun run build
	$(Q)cp $(addprefix web/,$(WEB_FILES)) ../ui/image-viewer/icon.svg aerogel.cfg.json dist/
	$(Q)cp -Rp web/vendor dist/
	$(call md_done,$(NAME) built)

testdata: | _md-banner
	$(call md_step,Data,scripts/make_testdata.py)
	$(Q)$(PYTHON) scripts/make_testdata.py testdata
	$(call md_done,testdata generated)

include $(CURDIR)/../viewers/app.mk

test: build aerogel-build | _md-banner
	$(call md_step,Test,unit_test.py && test_launch.py image-viewer)
	$(Q)$(PYTHON) scripts/unit_test.py
	$(Q)AEROGEL_DAEMON="$(DAEMON)" $(PYTHON) ../viewers/test_launch.py image-viewer
	$(call md_done,$(NAME) tests passed)

e2e: build testdata | _md-banner
	$(call md_step,E2E,scripts/e2e_test.py)
	$(Q)$(PYTHON) scripts/e2e_test.py
	$(call md_done,$(NAME) e2e tests passed)

clean: | _md-banner
	$(call md_step,Clean,dist testdata)
	$(Q)rm -rf dist testdata
	$(call md_done,$(NAME) cleaned)
