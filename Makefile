VERSION ?= 0.1.0
APP     := dist/macos/Pakon.app

.PHONY: build run install test test-release clean help

## Build release Pakon.app bundle (default)
build:
	@packaging/macos/build.sh "$(VERSION)"

## Build and launch Pakon.app
run: build
	@open "$(APP)"

## Build and install Pakon.app into /Applications
install: build
	@rm -rf /Applications/Pakon.app
	@cp -R "$(APP)" /Applications/Pakon.app
	@echo "Installed /Applications/Pakon.app"

## Run Swift test suite (debug)
test:
	@swift test --disable-xctest --enable-swift-testing

## Run Swift test suite (release)
test-release:
	@swift test -c release --disable-xctest --enable-swift-testing

## Remove build artifacts and bundle output
clean:
	@rm -rf .build dist packaging/macos/.cache

help:
	@echo "Targets:"
	@echo "  make               Build release dist/macos/Pakon.app (VERSION=$(VERSION))"
	@echo "  make run           Build and launch Pakon.app"
	@echo "  make install       Build and copy Pakon.app to /Applications"
	@echo "  make test          Run Swift test suite (debug)"
	@echo "  make test-release  Run Swift test suite (release)"
	@echo "  make clean         Remove build output and caches"
