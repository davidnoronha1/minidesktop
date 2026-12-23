# md-wallpaper: a front-end-only installed web app (image viewer + wallpaper layout previews).
# No compiler and no server at run time. The only native piece is aerogel's `app` and
# `install-pwa` commands, used by `make run` and `make install`.

NAME := md-wallpaper
ENV_PREFIX := MD_WALLPAPER
# The installed app's identity is its origin, so this port must stay fixed.
PORT ?= 5190

WEB_FILES := index.html md-wallpaper.css md-wallpaper.js library.js screen.js imageinfo.js tiff.js tiff-worker.js swaybg-math.js backends.js manifest.json icon.svg

.PHONY: all build dist testdata test e2e clean

all: build

build: dist

# dist/ is the whole app. sw.js (from ui/pwa) gets the list of every file (with a hash of their contents as the
# cache name), so an installed copy runs offline from its cache alone.
dist:
	rm -rf dist
	mkdir -p dist
	cp $(addprefix web/,$(WEB_FILES)) dist/
	cp -Rp web/components web/vendor ../ui dist/
	rm -rf dist/ui/pwa dist/ui/.gitignore
	cd dist && \
	files=$$(find . -type f | LC_ALL=C sort | sed 's|^\./||') && \
	cache="md-wallpaper-$$(for f in $$files; do printf '%s\n' "$$f"; cat "$$f"; done | sha256sum | cut -c1-16)" && \
	assets=$$(printf '%s\n' "/" $$(printf '%s\n' $$files | sed 's|^|/|') | awk 'BEGIN{printf "["} {printf "%s\"%s\"", (NR>1?",":""), $$0} END{print "]"}') && \
	sed -e "s|__MANIFEST__|{\"cache\":\"$$cache\",\"assets\":$$assets}|" ../../ui/pwa/sw.js > sw.js && \
	echo "Assembled dist/ ($$(echo $$files | wc -w) files, cache $$cache)"

testdata:
	$(PYTHON) scripts/make_testdata.py testdata

include $(CURDIR)/../ui/pwa/webapp.mk

# JS unit tests (placement math, shell/KDL quoting, header parsing) in headless Chromium.
test: build
	$(PYTHON) scripts/unit_test.py

# Headless Chromium end to end: picker shims, thumbnails, viewer, layouts, the launch path and
# the folder fallback. Writes screenshots into docs/.
e2e: build testdata
	$(PYTHON) scripts/e2e_test.py

clean:
	rm -rf dist testdata
