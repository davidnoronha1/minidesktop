NAME := md-record

.PHONY: all build test clean

all: build
	$(call md_done,$(NAME) built)

build: | _md-banner
	$(call md_step,Build,bun run build)
	$(Q)bun run build
	$(call md_done,$(NAME) built)

include $(CURDIR)/../viewers/app.mk

test: build aerogel-build | _md-banner
	$(call md_step,Test,bun run typecheck && test_launch.py record)
	$(Q)bun run typecheck
	$(Q)AEROGEL_DAEMON="$(DAEMON)" $(PYTHON) ../viewers/test_launch.py record
	$(call md_done,$(NAME) tests passed)

clean: | _md-banner
	$(call md_step,Clean,dist)
	$(Q)rm -rf dist
	$(call md_done,$(NAME) cleaned)
