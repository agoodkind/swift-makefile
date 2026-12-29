# Use this checkout for engine development. CI supplies its own verified binary.
SWIFT_MK_DEV_DIR := $(CURDIR)
SWIFT_MK_RELEASE_BUILD_CMD := bash scripts/release-build.sh

# Keep the macOS lockfile fixed. Native SwiftPM supports the compiler cache in this build.
SWIFT_FLAGS := --build-system native
ifeq ($(shell uname -s),Darwin)
SWIFT_FLAGS += --disable-automatic-resolution
endif
SWIFT_BUILD_CMD := swift build $(SWIFT_FLAGS) --product swift-mk
SWIFT_TEST_CMD := swift test $(SWIFT_FLAGS) --no-parallel
SWIFT_VERIFY_BUILD_CMD := swift build $(SWIFT_FLAGS) --configuration release --build-tests -Xswiftc -enable-testing
SWIFT_VERIFY_TEST_CMD := swift test $(SWIFT_FLAGS) --configuration release --skip-build --no-parallel
SWIFT_MK_BUILD_PRODUCTS := .build/debug/swift-mk

SWIFTCHECK_EXTRA_EXCLUDE_PATHS := unrouted_build_tooling:Sources/SwiftMkCore/Toolchain\.swift,unrouted_build_tooling:Sources/SwiftMkCore/Toolchain\+Generate\.swift,unrouted_build_tooling:Sources/SwiftMkCore/Toolchain\+TuistCache\.swift
PERIPHERY_ARGS := scan --config .periphery.yml --exclude-tests

.DEFAULT_GOAL := check
include bootstrap.mk

check build: xcode-file-header
