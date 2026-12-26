NAME := md-font

.PHONY: all build test clean

all: build

build:
	bun run build

include $(CURDIR)/../viewers/app.mk

test: build aerogel-build
	bun run typecheck
	AEROGEL_DAEMON="$(DAEMON)" $(PYTHON) ../viewers/test_launch.py font

clean:
	rm -rf dist
