NAME := md-pdf

define INSTALL_NOTE
@echo "To make md-pdf the default PDF viewer, run xdg-mime default md-pdf.desktop application/pdf"
endef

.PHONY: all build dist test clean

all: build
	$(call md_done,$(NAME) built)

build dist: | _md-banner
	$(call md_step,Build,scripts/build_dist.sh)
	$(Q)sh scripts/build_dist.sh
	$(call md_done,$(NAME) built)

include $(CURDIR)/../viewers/app.mk

test: build aerogel-build | _md-banner
	$(call md_step,Test,md_pdf_e2e.py && test_launch.py pdf)
	$(Q)$(PYTHON) scripts/md_pdf_e2e.py
	$(Q)AEROGEL_DAEMON="$(DAEMON)" $(PYTHON) ../viewers/test_launch.py pdf
	$(call md_done,$(NAME) tests passed)

clean: | _md-banner
	$(call md_step,Clean,dist dist-ui)
	-$(Q)rm -r dist dist-ui
	$(call md_done,$(NAME) cleaned)
