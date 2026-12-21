.PHONY: build verify verify-build verify-test verify-quality deploy install run generate

# swift-mk owns build-time code signing. Before any xcodebuild runs, ask the
# swift-mk binary for the signing xcconfig (built from DEVELOPMENT_TEAM /
# CODE_SIGN_IDENTITY / CODE_SIGN_STYLE) and export XCODE_XCCONFIG_FILE so it wins
# over every target's settings, including Tuist's per-target CODE_SIGN_IDENTITY =
# - default. It prints nothing when no signing values are set, so an unsigned
# build still works and nothing is forced. A consumer that already set
# XCODE_XCCONFIG_FILE is left untouched with a warning rather than clobbered. The
# prelude runs in the same shell as the build command so the export reaches it.
# The signing inputs are passed inline so swift-mk sees them whether they arrive
# as make variables (a -included local.xcconfig) or as the environment (CI); make
# expands an undefined variable to empty, which yields no override. SWIFT_MK_SIGN_*
# names from the real environment still win inside the binary.
SWIFT_MK_SIGN_KEYCHAIN_ENV = $(if $(strip $(CODE_SIGN_KEYCHAIN)$(SWIFT_MK_SIGN_KEYCHAIN)),CODE_SIGN_KEYCHAIN="$(CODE_SIGN_KEYCHAIN)" SWIFT_MK_SIGN_KEYCHAIN="$(SWIFT_MK_SIGN_KEYCHAIN)",)
SWIFT_MK_SHELL_COMMAND_SUBST = $$
SWIFT_MK_SIGNING_XCCONFIG_CMD = DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="$(CODE_SIGN_IDENTITY)" CODE_SIGN_STYLE="$(CODE_SIGN_STYLE)" "$(SWIFT_MK_BIN)" signing-xcconfig
SWIFT_MK_SIGNING_XCCONFIG_KEYCHAIN_CMD = DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="$(CODE_SIGN_IDENTITY)" CODE_SIGN_STYLE="$(CODE_SIGN_STYLE)" $(SWIFT_MK_SIGN_KEYCHAIN_ENV) "$(SWIFT_MK_BIN)" signing-xcconfig
SWIFT_MK_SIGNING_XCCONFIG_SELECTED_CMD = $(if $(strip $(CODE_SIGN_KEYCHAIN)$(SWIFT_MK_SIGN_KEYCHAIN)),$(SWIFT_MK_SIGNING_XCCONFIG_KEYCHAIN_CMD),$(SWIFT_MK_SIGNING_XCCONFIG_CMD))
SWIFT_MK_SIGNING_PRELUDE = xcc=""; if [ -n "$(strip $(SWIFT_MK_BIN))" ] && [ -x "$(SWIFT_MK_BIN)" ]; then xcc="$(SWIFT_MK_SHELL_COMMAND_SUBST)($(SWIFT_MK_SIGNING_XCCONFIG_SELECTED_CMD) 2>/dev/null || true)"; fi; if [ -n "$$xcc" ]; then if [ -n "$${XCODE_XCCONFIG_FILE:-}" ]; then echo "swift-build.mk: XCODE_XCCONFIG_FILE already set ($${XCODE_XCCONFIG_FILE}); leaving it, not applying swift-mk signing" >&2; else export XCODE_XCCONFIG_FILE="$$xcc"; fi; fi;
SWIFT_MK_SIGNING_PREFLIGHT = "$(SWIFT_MK_BIN)" signing-preflight
SWIFT_MK_SIGNING_REQUIRED = $(strip $(SWIFT_MK_VERIFY_XCCONFIG)$(if $(filter 1,$(SWIFT_MK_REQUIRE_SIGNING)),1,))

# Optional signature verification. A consumer opts in by setting the variables.
# Unset means no verification, so these never disturb an existing build. The
# settings check runs before the build (after generate) and the artifacts check
# after, both chained with && so a failure fails the build. The artifacts command
# defaults to `true` so the trailing `&&` always has a right-hand side.
#
# SWIFT_MK_VERIFY_XCCONFIG names the gitignored local xcconfig the team and
# identity live in, so verify-signing resolves the same inputs the override uses
# even when those values arrive as make variables rather than the environment.
# Without it a -included local.xcconfig leaves the verifier with no team, so it
# would skip the check instead of enforcing it. The --xcconfig flag parses up to
# the next option, so for the artifacts check it must follow the positional paths;
# leading it would swallow the bundle paths.
SWIFT_MK_VERIFY_XCCONFIG_ARGS = $(if $(strip $(SWIFT_MK_VERIFY_XCCONFIG)),--xcconfig $(SWIFT_MK_VERIFY_XCCONFIG),)
SWIFT_MK_VERIFY_SETTINGS_CMD = $(if $(and $(strip $(SWIFT_MK_VERIFY_WORKSPACE)),$(strip $(SWIFT_MK_VERIFY_SCHEME))),"$(SWIFT_MK_BIN)" verify-signing settings --workspace "$(SWIFT_MK_VERIFY_WORKSPACE)" --scheme "$(SWIFT_MK_VERIFY_SCHEME)" $(if $(strip $(SWIFT_MK_VERIFY_CONFIGURATION)),--configuration "$(SWIFT_MK_VERIFY_CONFIGURATION)") $(SWIFT_MK_VERIFY_XCCONFIG_ARGS) &&,)
SWIFT_MK_VERIFY_ARTIFACTS_CMD = $(if $(strip $(SWIFT_MK_VERIFY_SIGNING_PATHS)),"$(SWIFT_MK_BIN)" verify-signing artifacts $(SWIFT_MK_VERIFY_SIGNING_PATHS) $(SWIFT_MK_VERIFY_XCCONFIG_ARGS),true)

# Discover-and-verify every runnable product under a root, the counterpart to the
# explicit SWIFT_MK_VERIFY_SIGNING_PATHS list. A consumer that builds several
# products (an app plus platform variants) sets SWIFT_MK_VERIFY_SIGNING_ROOTS to the
# directory the build drops them under, and swift-mk finds each top-level .app and
# strictly verifies it, so the shippable products are checked as a whole with no
# per-path hand-listing. Simulator products are ad-hoc by design and are skipped.
# The --root flag parses up to the next option, so the roots come first and the
# --xcconfig args follow; leading --xcconfig would swallow the roots.
SWIFT_MK_VERIFY_SIGNING_ROOTS ?=
SWIFT_MK_VERIFY_PRODUCTS_CMD = $(if $(strip $(SWIFT_MK_VERIFY_SIGNING_ROOTS)),"$(SWIFT_MK_BIN)" verify-signing products --root $(SWIFT_MK_VERIFY_SIGNING_ROOTS) $(SWIFT_MK_VERIFY_XCCONFIG_ARGS),true)

# Post-build code signing for products the xcconfig override cannot reach. The
# override only affects xcodebuild; a bare SwiftPM binary from `swift build` is
# never signed by it. A consumer declares what to sign, and swift-mk signs it
# through the same canonical codesign channel and identity resolution as the build
# override:
#   SWIFT_MK_SIGN_PRODUCTS          literal built binary paths (no make wildcard;
#                                   a shell glob in the value is fine, expanded at
#                                   recipe time after the build).
#   SWIFT_MK_SIGN_BUNDLES_DIR       directory whose top-level *.bundle resource
#                                   bundles are discovered and signed too.
#   SWIFT_MK_SIGN_IDENTIFIER        one bundle id applied to every path, or
#   SWIFT_MK_SIGN_IDENTIFIER_PREFIX derive each id as <prefix>.<basename>.
#   CODE_SIGN_KEYCHAIN             keychain path passed to codesign --keychain.
# It runs only when something is declared and an identity is set (CODE_SIGN_IDENTITY
# or SWIFT_MK_SIGN_IDENTITY), so an unsigned build (no cert, the common local and
# fork case) is left untouched.
SWIFT_MK_SIGN_PRODUCTS ?=
SWIFT_MK_SIGN_BUNDLES_DIR ?=
SWIFT_MK_SIGN_IDENTIFIER ?=
SWIFT_MK_SIGN_IDENTIFIER_PREFIX ?=
SWIFT_MK_HAS_SIGN_WORK := $(strip $(SWIFT_MK_SIGN_PRODUCTS)$(SWIFT_MK_SIGN_BUNDLES_DIR))
SWIFT_MK_SIGN_ID_ARGS = $(if $(strip $(SWIFT_MK_SIGN_IDENTIFIER)),--identifier $(SWIFT_MK_SIGN_IDENTIFIER),$(if $(strip $(SWIFT_MK_SIGN_IDENTIFIER_PREFIX)),--identifier-prefix $(SWIFT_MK_SIGN_IDENTIFIER_PREFIX),))
SWIFT_MK_SIGN_BUNDLES_ARGS = $(if $(strip $(SWIFT_MK_SIGN_BUNDLES_DIR)),--bundles-in $(SWIFT_MK_SIGN_BUNDLES_DIR),)
SWIFT_MK_SIGN_KEYCHAIN_VALUE = $(if $(strip $(SWIFT_MK_SIGN_KEYCHAIN)),$(SWIFT_MK_SIGN_KEYCHAIN),$(CODE_SIGN_KEYCHAIN))
SWIFT_MK_SIGN_KEYCHAIN_ARG = $(if $(strip $(SWIFT_MK_SIGN_KEYCHAIN_VALUE)),--keychain "$(SWIFT_MK_SIGN_KEYCHAIN_VALUE)",)
SWIFT_MK_POST_BUILD_SIGN_BASE_CMD = && "$(SWIFT_MK_BIN)" codesign-run --mode binary $(SWIFT_MK_SIGN_ID_ARGS) $(SWIFT_MK_SIGN_BUNDLES_ARGS)
SWIFT_MK_POST_BUILD_SIGN_KEYCHAIN_CMD = $(SWIFT_MK_POST_BUILD_SIGN_BASE_CMD) $(SWIFT_MK_SIGN_KEYCHAIN_ARG) $(SWIFT_MK_SIGN_PRODUCTS)
SWIFT_MK_POST_BUILD_SIGN_NO_KEYCHAIN_CMD = $(SWIFT_MK_POST_BUILD_SIGN_BASE_CMD) $(SWIFT_MK_SIGN_PRODUCTS)
SWIFT_MK_POST_BUILD_SIGN_CMD = $(if $(SWIFT_MK_HAS_SIGN_WORK),$(if $(strip $(CODE_SIGN_IDENTITY))$(strip $(SWIFT_MK_SIGN_IDENTITY)),$(if $(strip $(SWIFT_MK_SIGN_KEYCHAIN_VALUE)),$(SWIFT_MK_POST_BUILD_SIGN_KEYCHAIN_CMD),$(SWIFT_MK_POST_BUILD_SIGN_NO_KEYCHAIN_CMD)),),)

# Use relative targets for the record and configuration key.
SWIFT_MK_FRESH_VARIANT ?=
SWIFT_MK_FRESH_VARIANT_NAME := $(strip $(SWIFT_MK_FRESH_VARIANT))
SWIFT_MK_FRESH_DIR := .make/.build
ifneq ($(SWIFT_MK_FRESH_VARIANT_NAME),)
SWIFT_MK_FRESH_DIR := $(SWIFT_MK_FRESH_DIR)/$(SWIFT_MK_FRESH_VARIANT_NAME)
endif
SWIFT_MK_FRESH_RECORD := $(SWIFT_MK_FRESH_DIR)/last-success
SWIFT_MK_FRESH_KEY_FILE := $(SWIFT_MK_FRESH_DIR)/config-key

# Export the key verbatim. Build commands and signing identities may contain quotes.
SWIFT_MK_FRESH_CONFIG_KEY := $(SWIFT_BUILD_CMD)|$(SWIFT_GENERATE_CMD)|$(SWIFT_XCODE_CONFIGURATION)|$(DEVELOPMENT_TEAM)|$(CODE_SIGN_IDENTITY)|$(CODE_SIGN_STYLE)|$(CODE_SIGN_KEYCHAIN)|$(SWIFT_MK_SIGN_PRODUCTS)|$(SWIFT_MK_SIGN_BUNDLES_DIR)|$(SWIFT_MK_SIGN_IDENTIFIER)|$(SWIFT_MK_SIGN_IDENTIFIER_PREFIX)|$(SWIFT_MK_SIGN_IDENTITY)
export SWIFT_MK_FRESH_CONFIG_KEY

SWIFT_MK_FRESH_PRODUCTS ?=
SWIFT_MK_FRESH_QUOTED_PRODUCTS = $(foreach product,$(SWIFT_MK_FRESH_PRODUCTS),'$(product)')
SWIFT_MK_FRESH_ARGS = \
	$(if $(SWIFT_MK_FRESH_VARIANT_NAME),--variant '$(SWIFT_MK_FRESH_VARIANT_NAME)') \
	$(foreach product,$(SWIFT_MK_FRESH_QUOTED_PRODUCTS),--product $(product))
SWIFT_MK_FRESH_FORCE := $(strip \
	$(filter-out 0 false no off,$(FORCE)) \
	$(filter 0 false no off,$(SWIFT_MK_BUILD_FRESH)))

# Both build and verify-build record the same successful build.
SWIFT_MK_TOUCH_RECORD = mkdir -p "$(SWIFT_MK_FRESH_DIR)" && touch "$(SWIFT_MK_FRESH_RECORD)"
SWIFT_MK_RECORD_BUILD = \
	"$(SWIFT_MK_BIN)" build-fresh record $(SWIFT_MK_FRESH_ARGS) && $(SWIFT_MK_TOUCH_RECORD)

# Standalone signing and verification targets can include this file without swift.mk.
# GNU Make 3.81 expands prerequisites even for targets it does not run.
ifdef SWIFT_MK_HELPER_DIR
SWIFT_MK_FRESH_INPUTS = $(or \
	$(shell bash "$(SWIFT_MK_HELPER_DIR)/swift-mk-fresh-inputs.sh" "$(SWIFT_MK_BIN)"),\
	$(error swift-makefile could not list the build inputs))
endif

build: $(SWIFT_MK_FRESH_RECORD)

# Recheck the configuration and declared products on every build.
.PHONY: swift-mk-fresh-key
$(SWIFT_MK_FRESH_KEY_FILE): swift-mk-fresh-key
	@bash "$(SWIFT_MK_HELPER_DIR)/swift-mk-fresh-key.sh" "$@" $(SWIFT_MK_FRESH_QUOTED_PRODUCTS)

# Split so a CI job can run each stage as its own step with its own named check.
verify: verify-build verify-test verify-quality

# The build enters through `swift-mk build`, which marks GateProof first. The
# source-quality gates belong to verify-quality, so this build subprocess skips
# inline gates and does not run the compile-based dead-code gate.
verify-build: swift-mk-bin
	@set -eu; \
		verify_build_cmd="$${SWIFT_VERIFY_BUILD_CMD:-$${SWIFT_BUILD_CMD:-}}"; \
		if [ -z "$$verify_build_cmd" ]; then \
			echo "swift-build.mk: neither SWIFT_VERIFY_BUILD_CMD nor SWIFT_BUILD_CMD is set"; \
			exit 1; \
		fi; \
		$(if $(strip $(SWIFT_GENERATE_CMD)),if ! { $(SWIFT_GENERATE_CMD); }; then echo "swift-build.mk: verify generate step failed" >&2; exit 1; fi;,) \
		if ! { \
			$(SWIFT_MK_SIGNING_PRELUDE) \
			$(SWIFT_MK_VERIFY_SETTINGS_CMD) \
			$(if $(strip $(SWIFT_GENERATE_CMD)),SWIFT_MK_GENERATED=1 )SWIFT_MK_SKIP_INLINE_GATES=1 \
				SWIFT_BUILD_CMD="$$verify_build_cmd" \
				"$(SWIFT_MK_BIN)" build \
				$(SWIFT_MK_POST_BUILD_SIGN_CMD) \
				&& $(SWIFT_MK_VERIFY_ARTIFACTS_CMD) \
				&& $(SWIFT_MK_VERIFY_PRODUCTS_CMD); \
		}; then exit 1; fi; \
		if [ -z "$${SWIFT_VERIFY_BUILD_CMD:-}" ] || [ "$${SWIFT_VERIFY_BUILD_CMD}" = "$${SWIFT_BUILD_CMD:-}" ]; then \
			$(SWIFT_MK_RECORD_BUILD); \
		fi

# SWIFT_MK_GENERATED=1 because generation ran in verify-build, whether chained
# here by `verify` or as the previous CI step on the same checkout.
verify-test: swift-mk-bin
	@set -eu; \
		verify_test_cmd="$${SWIFT_VERIFY_TEST_CMD:-$${SWIFT_TEST_CMD:-}}"; \
		if [ -z "$$verify_test_cmd" ]; then \
			echo "swift-build.mk: neither SWIFT_VERIFY_TEST_CMD nor SWIFT_TEST_CMD is set"; \
			exit 1; \
		fi; \
		$(if $(strip $(SWIFT_GENERATE_CMD)),SWIFT_MK_GENERATED=1 ) \
			SWIFT_TEST_CMD="$$verify_test_cmd" \
			"$(SWIFT_MK_BIN)" test

# The decoupled lint gates and the dependency audit; no product compiles here.
verify-quality: swift-mk-bin
	@set -eu; \
		$(if $(strip $(SWIFT_GENERATE_CMD)),SWIFT_MK_GENERATED=1 ) \
			LINT_GATES="lint-swiftlint lint-format lint-complexity swiftcheck-extra" \
			"$(SWIFT_MK_BIN)" lint; \
		"$(SWIFT_MK_BIN)" audit

# The order-only prerequisite checks the engine without invalidating the record.
# When Make generates sources, SWIFT_MK_GENERATED prevents a second generation.
.SECONDEXPANSION:
$(SWIFT_MK_FRESH_RECORD): $$(SWIFT_MK_FRESH_INPUTS) $(MAKEFILE_LIST) $(SWIFT_MK_FRESH_KEY_FILE) | swift-mk-bin
	@if [ -z "$(SWIFT_MK_FRESH_FORCE)" ] && "$(SWIFT_MK_BIN)" build-fresh check $(SWIFT_MK_FRESH_ARGS); then \
		echo "swift-build.mk: build up to date, skipping (FORCE=1 to rebuild)"; \
		$(SWIFT_MK_TOUCH_RECORD); \
	else \
		$(SWIFT_MK_SIGNING_PRELUDE) \
			$(if $(SWIFT_MK_SIGNING_REQUIRED),$(SWIFT_MK_SIGNING_PREFLIGHT) && ,) \
			$(if $(strip $(SWIFT_GENERATE_CMD)),$(SWIFT_GENERATE_CMD) &&,) \
			$(SWIFT_MK_VERIFY_SETTINGS_CMD) \
			$(if $(strip $(SWIFT_GENERATE_CMD)),SWIFT_MK_GENERATED=1 ,)"$(SWIFT_MK_BIN)" build \
			$(SWIFT_MK_POST_BUILD_SIGN_CMD) \
			&& $(SWIFT_MK_VERIFY_ARTIFACTS_CMD) \
			&& $(SWIFT_MK_RECORD_BUILD); \
	fi
# The fresh branch touches the stamp so a content-identical mtime churn (a checkout
# or a no-op formatter pass that flips file mtimes but not bytes) resets the stamp
# past the inputs; the next make run then hits make's own no-op with no recipe at all.

# Consumers that define their own `run` set SWIFT_MK_OWN_RUN := 1 before include,
# so this default does not collide and Make does not warn about overriding it.
ifeq ($(strip $(SWIFT_MK_OWN_RUN)),)
run: build
ifeq ($(strip $(SWIFT_RUN_CMD)),)
	@echo "swift-build.mk: SWIFT_RUN_CMD is not set"; exit 1
else
	@$(SWIFT_RUN_CMD)
endif
endif

generate: $(if $(SWIFT_MK_SIGNING_REQUIRED),swift-mk-bin,)
ifeq ($(strip $(SWIFT_GENERATE_CMD)),)
	@echo "generate: no generate command configured"; exit 0
else
	@$(if $(SWIFT_MK_SIGNING_REQUIRED),$(SWIFT_MK_SIGNING_PREFLIGHT) && ,)$(SWIFT_GENERATE_CMD)
endif

deploy: build
ifeq ($(strip $(SWIFT_DEPLOY_CMD)),)
	@echo "swift-build.mk: SWIFT_DEPLOY_CMD is not set"; exit 1
else
	@$(SWIFT_MK_SIGNING_PRELUDE) $(SWIFT_DEPLOY_CMD) && $(SWIFT_MK_VERIFY_ARTIFACTS_CMD)
endif

install: deploy
