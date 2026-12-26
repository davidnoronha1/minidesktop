NAME := md-pdf

define INSTALL_NOTE
@echo "To make md-pdf the default PDF viewer, run xdg-mime default md-pdf.desktop application/pdf"
endef

.PHONY: all build dist test clean

all: build

build dist:
	sh scripts/build_dist.sh

include $(CURDIR)/../viewers/app.mk

test: build aerogel-build
	$(PYTHON) scripts/md_pdf_e2e.py
	AEROGEL_DAEMON="$(DAEMON)" $(PYTHON) ../viewers/test_launch.py pdf

clean:
	-rm -r dist dist-ui
