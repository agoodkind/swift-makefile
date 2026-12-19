CONFIG ?= Debug
TAG ?= one

SWIFT_MK_BIN := $(CURDIR)/swift-mk
SWIFT_MK_HELPER_DIR := $(CURDIR)/scripts
SWIFT_BUILD_CMD = printf 'build %s\n' '$(CONFIG)' >> "$$ENGINE_LOG" && mkdir -p .build && printf 'product\n' > .build/product
export SWIFT_BUILD_CMD

swift-mk-bin: ;

include swift-build.mk

SWIFT_MK_FRESH_CONFIG_KEY += TAG=$(TAG)
SWIFT_MK_FRESH_PRODUCTS += .build/product
