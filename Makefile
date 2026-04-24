.PHONY: build package test clean

build:
	./scripts/build-release.sh

package: build
	./scripts/package-release.sh

test:
	cd launcher && go test ./...

clean:
	rm -rf dist
