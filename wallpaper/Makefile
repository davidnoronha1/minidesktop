NAME := md-wallpaper
WEB_FILES := screen.js imageinfo.js tiff.js tiff-worker.js layouts.js

.PHONY: all build dist testdata test e2e clean

all: build

build: dist

dist:
	bun run build
	cp $(addprefix web/,$(WEB_FILES)) ../ui/wallpaper/icon.svg aerogel.cfg.json dist/
	cp -Rp web/vendor dist/

testdata:
	$(PYTHON) scripts/make_testdata.py testdata

include $(CURDIR)/../viewers/app.mk

test: build aerogel-build
	$(PYTHON) scripts/unit_test.py
	AEROGEL_DAEMON="$(DAEMON)" $(PYTHON) ../viewers/test_launch.py wallpaper

e2e: build testdata
	$(PYTHON) scripts/e2e_test.py

clean:
	rm -rf dist testdata
