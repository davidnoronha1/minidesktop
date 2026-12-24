NAME := md-font

.PHONY: all build test clean

all: build

build:
	bun run build

include $(CURDIR)/../viewers/app.mk

test: build
	bun run typecheck

clean:
	rm -rf dist
