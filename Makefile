.PHONY: build test package version

build:
	./源码/build.sh

test:
	./scripts/test.sh

package: test
	./scripts/package.sh

version:
	python3 scripts/version.py
