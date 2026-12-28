# The engine provides these recipes. Add project recipes under distinct target names.
override _swift_mk_shared := $(lastword $(MAKEFILE_LIST))
ifeq ($(.DEFAULT_GOAL),)
.DEFAULT_GOAL := help
endif
SWIFT_MK_BIN ?= .make/swift-mk
export SWIFT_MK_BIN
export $(filter SWIFT% PERIPHERY% LINT_% BASELINE_% OSV_% XCODE_% CODE_SIGN_% APPLE_% RELEASE_%,$(.VARIABLES))
export CONFIG DEVELOPMENT_TEAM RULE FORCE
ifneq ($(strip $(SWIFT_MK_REQUIRED_SETTINGS)),)
export $(SWIFT_MK_REQUIRED_SETTINGS)
endif

override _swift_mk_baselines := baseline lint-swiftlint-baseline lint-complexity-baseline \
	lint-deadcode-baseline swiftcheck-extra-baseline
override _swift_mk_targets := help check lint fmt lint-tools lint-files lint-diff lint-format \
	lint-swiftlint lint-swiftlint-scope lint-complexity lint-targets lint-deadcode swiftcheck-extra \
	quality-guard analyze audit log-audit build-check test generate run deploy install clean \
	verify verify-build verify-test verify-quality release release-check release-snapshot \
	release-build release-meta release-publish swift-mk-bin swift-mk-notice swift-mk-sync \
	update-swift-mk smoke-fetch install-hooks xcode-file-header baseline-add-new \
	lint-swiftlint-baseline-scope lint-swiftlint-baseline-scope-accept-new \
	$(_swift_mk_baselines) $(addsuffix -accept-new,$(_swift_mk_baselines)) \
	$(addsuffix -prune-fixed,$(_swift_mk_baselines)) $(addsuffix -remove-fixed,$(_swift_mk_baselines))

.PHONY: $(_swift_mk_targets) build .swift-mk-force
$(_swift_mk_targets):
	@"$(SWIFT_MK_BIN)" make "$@"

# A consumer target can depend on build even when the initial goals omit it.
ifneq ($(filter build,$(MAKECMDGOALS) $(if $(MAKECMDGOALS),,$(.DEFAULT_GOAL))),)
override _swift_mk_variant := $(or $(strip $(SWIFT_MK_BUILD_VARIANT)),default)
override _swift_mk_dir := .make/build/$(_swift_mk_variant)
override _swift_mk_stamp := $(_swift_mk_dir)/stamp
override _swift_mk_settings := $(_swift_mk_dir)/settings
override _swift_mk_quote = '$(subst ','"'"',$(1))'
override _swift_mk_keys := SWIFT_MK_BUILD_INPUTS SWIFT_MK_BUILD_PRODUCTS SWIFT_MK_BUILD_SETTINGS \
	SWIFT_MK_BUILD_VARIANT SWIFT_MK_GENERATE_OUTPUTS SWIFT_BUILD_CMD SWIFT_GENERATE_CMD \
	SWIFT_XCODE_CONFIGURATION CONFIG CODE_SIGN_IDENTITY DEVELOPMENT_TEAM

ifneq ($(_SWIFT_MK_VALIDATE_PARSE),1)
override _swift_mk_inputs := $(shell _SWIFT_MK_MAKEFILES=$(call _swift_mk_quote,$(MAKEFILE_LIST)) \
	$(foreach key,$(_swift_mk_keys),$(key)=$(call _swift_mk_quote,$($(key)))) \
	"$(SWIFT_MK_BIN)" build-inputs --make --settings $(call _swift_mk_quote,$(_swift_mk_settings)))
ifneq ($(firstword $(_swift_mk_inputs)),__swift_mk_inputs_ok__)
$(error swift-mk could not list the build inputs)
endif
endif

build: $(_swift_mk_stamp)
	@:
# Make expands the prerequisite list once. Convert each escaped dollar pair to one literal.
$(_swift_mk_stamp): $(subst $$$$,$$,$(subst __swift_mk_inputs_ok__,,$(_swift_mk_inputs))) \
	$(_swift_mk_settings) $(if $(filter 1,$(FORCE)),.swift-mk-force)
	@"$(SWIFT_MK_BIN)" make build
	@touch "$@"
else
build:
	@"$(SWIFT_MK_BIN)" make build
endif

ifneq ($(_SWIFT_MK_VALIDATE_PARSE),1)
override _swift_mk_pid := $(shell echo $$PPID)
ifneq ($(shell "$(SWIFT_MK_BIN)" validate-make --make-pid $(_swift_mk_pid) --shared-file "$(_swift_mk_shared)"),ok)
$(error swift-makefile recipe validation failed)
endif
endif
