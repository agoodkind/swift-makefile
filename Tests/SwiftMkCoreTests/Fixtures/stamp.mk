SWIFT_MK_BIN := ./engine
SWIFT_MK_BUILD_PRODUCTS := "App Product"
SWIFT_MK_BUILD_VARIANT := test
SWIFT_MK_BUILD_SETTINGS := $(MODE)
ifeq ($(BEFORE),1)
$(REPLACEMENT):
	@touch replaced
endif
include .make/swift.mk
ifneq ($(BEFORE),1)
ifneq ($(REPLACEMENT),)
$(REPLACEMENT):
	@touch replaced
endif
endif
custom:
	@touch custom-ran
