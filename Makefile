VERSION ?= 0.1.0
CONFIG  ?= release
APP     := dist/macos/Pakon.app

# If `make release run` or `make debug run` is invoked, keep `run`/`install`
# aligned with that requested build config instead of rebuilding with the default.
ifneq ($(filter release,$(MAKECMDGOALS)),)
CONFIG := release
else ifneq ($(filter debug,$(MAKECMDGOALS)),)
CONFIG := debug
endif

.PHONY: build release debug run install test test-unit test-ui test-e2e test-release clean help

## Build Pakon.app bundle (default: release; override with CONFIG=debug|fast)
build:
	@PAKON_BUILD_CONFIG="$(CONFIG)" packaging/macos/build.sh "$(VERSION)"

## Build full WMO release Pakon.app bundle
release:
	@PAKON_BUILD_CONFIG=release packaging/macos/build.sh "$(VERSION)"

## Build unoptimized debug Pakon.app bundle (for agents / local debugging)
debug:
	@PAKON_BUILD_CONFIG=debug packaging/macos/build.sh "$(VERSION)"

## Build and launch Pakon.app
run: build
	@open "$(APP)"

## Build and install Pakon.app into /Applications
install: build
	@rm -rf /Applications/Pakon.app
	@cp -R "$(APP)" /Applications/Pakon.app
	@echo "Installed /Applications/Pakon.app"

## Run Swift test suite (all 8 targets, debug)
test:
	@swift test --disable-xctest --enable-swift-testing

## Run fast headless unit tests (skips UI and E2E targets)
test-unit:
	@swift test --disable-xctest --enable-swift-testing --skip PakonUITests --skip PakonE2ETests

## Run UI rendering & shortcut contract tests
test-ui:
	@swift test --disable-xctest --enable-swift-testing --filter PakonUITests

## Run headless virtual-scanner end-to-end tests
test-e2e:
	@swift test --disable-xctest --enable-swift-testing --filter PakonE2ETests

## Run Swift test suite (release)
test-release:
	@swift test -c release --disable-xctest --enable-swift-testing

## Remove build artifacts and bundle output
clean:
	@rm -rf .build dist packaging/macos/.cache

help:
	@echo "Targets:"
	@echo "  make               Build dist/macos/Pakon.app (VERSION=$(VERSION), CONFIG=$(CONFIG))"
	@echo "  make release       Build full WMO release dist/macos/Pakon.app"
	@echo "  make debug         Build unoptimized debug dist/macos/Pakon.app (for agents / debugging)"
	@echo "  make run           Build and launch Pakon.app"
	@echo "  make install       Build and copy Pakon.app to /Applications"
	@echo "  make test          Run all 8 Swift test targets (debug)"
	@echo "  make test-unit     Run fast headless unit tests (skips UI & E2E)"
	@echo "  make test-ui       Run offscreen UI & shortcut contract tests"
	@echo "  make test-e2e      Run headless virtual-scanner E2E tests"
	@echo "  make test-release  Run all 8 Swift test targets (release)"
	@echo "  make clean         Remove build output and caches"
