VERSION ?= 0.1.0
CONFIG  ?= fast
APP     := dist/macos/Pakon.app

# Align CONFIG when an explicit build-mode goal is passed (e.g. `make release run`
# or `make debug run`), and default `make install` to release unless the caller
# explicitly requested `debug`, `fast`, or `CONFIG=...`.
ifneq ($(filter release,$(MAKECMDGOALS)),)
CONFIG := release
else ifneq ($(filter debug,$(MAKECMDGOALS)),)
CONFIG := debug
else ifneq ($(filter fast,$(MAKECMDGOALS)),)
CONFIG := fast
else ifneq ($(filter install,$(MAKECMDGOALS)),)
ifeq ($(origin CONFIG),file)
CONFIG := release
endif
endif

.PHONY: build fast release debug run install test test-unit test-ui test-e2e test-release clean help

## Build Pakon.app bundle (default: fast incremental -O; override with CONFIG=debug|release)
build:
	@PAKON_BUILD_CONFIG="$(CONFIG)" packaging/macos/build.sh "$(VERSION)"

## Build fast incremental -O Pakon.app bundle
fast: build

## Build full WMO release Pakon.app bundle
release: build

## Build unoptimized debug Pakon.app bundle (for agents / local debugging)
debug: build

## Build and launch Pakon.app
run: build
	@open "$(APP)"

## Build (release by default) and install Pakon.app into /Applications
install: build
	@rm -rf /Applications/Pakon.app
	@cp -R "$(APP)" /Applications/Pakon.app
	@echo "Installed /Applications/Pakon.app"

## Run Swift test suite (all 9 targets in parallel, debug)
test:
	@packaging/scripts/run-tests.sh --config debug

## Run fast headless unit tests in parallel (skips UI and E2E targets)
test-unit:
	@packaging/scripts/run-tests.sh --config debug --skip PakonUITests --skip PakonE2ETests

## Run UI rendering & shortcut contract tests
test-ui:
	@packaging/scripts/run-tests.sh --config debug --only PakonUITests

## Run headless virtual-scanner end-to-end tests
test-e2e:
	@packaging/scripts/run-tests.sh --config debug --only PakonE2ETests

## Run Swift test suite (all 9 targets in parallel, release)
test-release:
	@packaging/scripts/run-tests.sh --config release

## Remove build artifacts and bundle output
clean:
	@rm -rf .build dist packaging/macos/.cache

help:
	@echo "Targets:"
	@echo "  make               Build dist/macos/Pakon.app (VERSION=$(VERSION), CONFIG=$(CONFIG))"
	@echo "  make fast          Build fast incremental -O dist/macos/Pakon.app"
	@echo "  make release       Build full WMO release dist/macos/Pakon.app"
	@echo "  make debug         Build unoptimized debug dist/macos/Pakon.app (for agents / debugging)"
	@echo "  make run           Build and launch Pakon.app"
	@echo "  make install       Build and copy Pakon.app to /Applications"
	@echo "  make test          Run all 9 Swift test targets in parallel (debug)"
	@echo "  make test-unit     Run fast headless unit tests in parallel (skips UI & E2E)"
	@echo "  make test-ui       Run offscreen UI & shortcut contract tests"
	@echo "  make test-e2e      Run headless virtual-scanner E2E tests"
	@echo "  make test-release  Run all 9 Swift test targets in parallel (release)"
	@echo "  make clean         Remove build output and caches"
