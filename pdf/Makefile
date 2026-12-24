# md-pdf: a front-end-only installed web app (pdf.js + File System Access API).
# No compiler, no server at run time. `make install` only needs headless Chromium once.

NAME := md-pdf
ENV_PREFIX := MD_PDF
# The installed app's identity is its origin, so this port must stay fixed.
PORT ?= 5189
CHROMIUM_LAUNCH_FLAGS := --disable-features=WebAppInstallDialog

ifneq ($(FILE),)
define RUN_NOTE
@echo "md-pdf: WARNING: this installs the working-copy version of md-pdf into the shared web app"
@echo "profile, replacing the installed md-pdf app. To restore the installed version, run"
@echo "make install from the version you want (it installs the same way)."
endef
endif
define INSTALL_NOTE
@echo "To make md-pdf the default PDF viewer, run this yourself (make never changes it):"
@echo "  xdg-mime default md-pdf.desktop application/pdf"
endef
UNINSTALL_NOTE := default mime associations were not changed

.PHONY: all build dist test clean

all: build

build dist:
	sh scripts/build_dist.sh

include $(CURDIR)/../pwa/webapp.mk

# End-to-end tests in headless Chromium, in temporary HOME and XDG directories.
test: build aerogel-build
	AEROGEL="$(AEROGEL)" CHROMIUM="$(CHROMIUM)" $(PYTHON) scripts/md_pdf_e2e.py

clean:
	-rm -r dist
