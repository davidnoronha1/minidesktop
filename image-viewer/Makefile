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

build: dist

dist:
	bun run build
	cp $(addprefix web/,$(WEB_FILES)) ../ui/image-viewer/icon.svg aerogel.cfg.json dist/
	cp -Rp web/vendor dist/

testdata:
	$(PYTHON) scripts/make_testdata.py testdata

include $(CURDIR)/../viewers/app.mk

test: build aerogel-build
	$(PYTHON) scripts/unit_test.py
	AEROGEL_DAEMON="$(DAEMON)" $(PYTHON) ../viewers/test_launch.py image-viewer

e2e: build testdata
	$(PYTHON) scripts/e2e_test.py

clean:
	rm -rf dist testdata
