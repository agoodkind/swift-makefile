.PHONY: build verify deploy install clean help run generate lint lint-tools lint-swiftlint \
	lint-swiftlint-baseline lint-swiftlint-baseline-prune-fixed lint-swiftlint-baseline-remove-fixed lint-swiftlint-baseline-accept-new \
	lint-files lint-diff lint-format lint-complexity lint-complexity-baseline lint-complexity-baseline-prune-fixed lint-complexity-baseline-remove-fixed lint-complexity-baseline-accept-new fmt test analyze audit build-check check \
	lint-deadcode lint-deadcode-baseline lint-deadcode-baseline-prune-fixed lint-deadcode-baseline-remove-fixed lint-deadcode-baseline-accept-new \
	swiftcheck-extra swiftcheck-extra-baseline swiftcheck-extra-baseline-prune-fixed swiftcheck-extra-baseline-remove-fixed swiftcheck-extra-baseline-accept-new swiftcheck-extra-bin \
	baseline baseline-prune-fixed baseline-remove-fixed baseline-accept-new baseline-add-new \
	swift-mk-bin swift-mk-notice quality-guard lint-swiftlint-scope lint-swiftlint-baseline-scope lint-swiftlint-baseline-scope-accept-new \
	swift-mk-sync update-swift-mk smoke-fetch update-consumers update-consumers-dry-run log-audit install-hooks xcode-file-header

help::
	@printf '%s\n' 'Canonical entry points:'
	@printf '  %-40s %s\n' 'build' 'run build-check, then execute SWIFT_BUILD_CMD'
	@printf '  %-40s %s\n' 'SWIFT_XCODE_ALLOW_PROVISIONING_UPDATES=1' 'allow Xcode to update signing profiles during builds and tests'
	@printf '  %-40s %s\n' 'verify' 'run the verify build and test (default the normal build and test), then the source quality gates'
	@printf '  %-40s %s\n' 'SWIFT_VERIFY_BUILD_CMD=...' 'override the verify build command; default SWIFT_BUILD_CMD'
	@printf '  %-40s %s\n' 'SWIFT_VERIFY_TEST_CMD=...' 'override the verify test command; default SWIFT_TEST_CMD'
	@printf '  %-40s %s\n' 'build FORCE=1' 'force a full build, skipping the freshness no-op'
	@printf '  %-40s %s\n' 'build SWIFT_MK_BUILD_FRESH=0' 'disable the freshness no-op for this run'
	@printf '  %-40s %s\n' 'run' 'run build, then execute SWIFT_RUN_CMD'
	@printf '  %-40s %s\n' 'deploy' 'run build, then execute SWIFT_DEPLOY_CMD'
	@printf '  %-40s %s\n' 'install' 'alias for deploy'
	@printf '  %-40s %s\n' 'generate' 'execute SWIFT_GENERATE_CMD when configured'
	@printf '  %-40s %s\n' 'clean' 'remove .build and the engine DerivedData'
	@printf '  %-40s %s\n' 'check' 'alias for lint'
	@printf '  %-40s %s\n' 'lint' 'run every lint gate'
	@printf '  %-40s %s\n' 'build-check' 'run lint and audit'
	@printf '  %-40s %s\n' 'fmt' 'apply swift-format in place'
	@printf '  %-40s %s\n' 'test' 'execute SWIFT_TEST_CMD'
	@printf '  %-40s %s\n' 'analyze' 'run deadcode analysis and SWIFT_ANALYZE_CMD'
	@printf '  %-40s %s\n' 'audit' 'run dependency audit and SWIFT_AUDIT_EXTRA_CMD'
	@printf '\n%s\n' 'Consumer preflight rail:'
	@printf '  %-40s %s\n' 'SWIFT_PREFLIGHT_CHECK_CMD=...' 'assert a build requirement before the gate chain'
	@printf '  %-40s %s\n' 'SWIFT_PREFLIGHT_ENSURE_CMD=...' 'establish the requirement when the check misses'
	@printf '\n%s\n' 'Build caching:'
	@printf '  %-40s %s\n' 'SWIFT_MK_SWIFT_CACHE=auto|1|0' 'default local SwiftPM and Xcode cache policy'
	@printf '  %-40s %s\n' 'SWIFT_MK_SWIFTPM_CACHE=auto|1|0' 'override SwiftPM cache policy'
	@printf '  %-40s %s\n' 'SWIFT_MK_XCODE_CACHE=auto|1|0' 'override local Xcode compilation cache policy'
	@printf '  %-40s %s\n' 'SWIFT_MK_XCODE_CACHE_PREFIX_MAP=auto|1|0' 'remap absolute paths for cross-runner cache hits'
	@printf '  %-40s %s\n' 'SWIFT_MK_XCODE_CACHE_PATH=...|off' 'shared CAS store path, kept outside DerivedData'
	@printf '  %-40s %s\n' 'SWIFT_MK_XCODE_CACHE_DIAGNOSTICS=1' 'emit Xcode compilation cache diagnostic remarks'
	@printf '  %-40s %s\n' 'SWIFT_MK_SWIFTPM_CACHE_PATH=...' 'relocate the swift build compilation cache store (on by default, no opt-out)'
	@printf '  %-40s %s\n' 'SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS=1' 'emit swift build compilation cache diagnostic remarks'
	@printf '  %-40s %s\n' 'SWIFT_MK_SWIFTPM_CACHE_ARGS=...' 'override shared SwiftPM cache flags'
	@printf '  %-40s %s\n' 'ccache/sccache' 'C-family cache tools; not Swift compilation caches'
	@printf '\n%s\n' 'Scoped iteration:'
	@printf '  %-40s %s\n' 'lint-diff' 'run scoped lint against staged Swift files'
	@printf '  %-40s %s\n' 'lint-files LINT_FILES=...' 'run scoped lint against listed files'
	@printf '\n%s\n' 'Lint sub-targets:'
	@printf '  %-40s %s\n' 'lint-tools' 'install or verify swift-format, SwiftLint, Periphery, and osv-scanner'
	@printf '  %-40s %s\n' 'lint-swiftlint' 'SwiftLint with baseline gate'
	@printf '  %-40s %s\n' 'lint-format' 'swift-format diff gate'
	@printf '  %-40s %s\n' 'lint-complexity' 'SwiftLint metrics with baseline gate'
	@printf '  %-40s %s\n' 'lint-deadcode' 'Periphery with baseline gate'
	@printf '  %-40s %s\n' 'swiftcheck-extra' 'custom SwiftSyntax analyzers with baseline gate'
	@printf '\n%s\n' 'Baseline maintenance (maintainer use, guarded by BASELINE_CONFIRM and BASELINE_TOKEN):'
	@printf '  %-40s %s\n' 'baseline' 'refresh the recorded baselines'
	@printf '\n%s\n' 'Pipeline maintenance:'
	@printf '  %-40s %s\n' 'swift-mk-sync / update-swift-mk' 'refresh swift.mk, helper scripts, configs, modules, and swiftcheck source'
	@printf '  %-40s %s\n' 'smoke-fetch' 'force a fetch-path smoke run'
	@printf '  %-40s %s\n' 'update-consumers' 'refresh every opted-in consumer repo'
	@printf '  %-40s %s\n' 'update-consumers-dry-run' 'show fleet update work without writes'

ifneq ($(strip $(MAKECMDGOALS)),help)

SWIFT_MK_BASE_URL ?= https://raw.githubusercontent.com/agoodkind/swift-makefile/main
SWIFT_MK_API_REPO ?= agoodkind/swift-makefile
SWIFT_MK_API_REF ?= main
# Environment, command-line, and override assignments keep source mode even for main.
# A Makefile assignment pins only when its value differs from main.
SWIFT_MK_API_REF_PINNED := $(if $(filter-out file default undefined automatic,$(origin SWIFT_MK_API_REF)),1,)
# A build checkout must disable release selection during bootstrap as well as resolve.
SWIFT_MK_BUILD_REPO ?=
# The download-host override permits local-server tests of the Makefile fetch
# path.
SWIFT_MK_CODELOAD_BASE ?= https://codeload.github.com

# Trace initialization runs during makefile parsing.
# Missing trace scripts do not stop parsing.
# The development-directory guard prevents an empty SWIFT_MK_DEV_DIR from
# selecting /scripts/swift-mk-trace.sh.
# Make splits lists on spaces. Escape only when a path enters a list.
swift_mk_space := $(subst ,, )
swift_mk_path = $(subst $(swift_mk_space),\ ,$(1))
SWIFT_MK_TRACE_SCRIPT := $(firstword \
	$(wildcard $(dir $(lastword $(MAKEFILE_LIST)))scripts/swift-mk-trace.sh) \
	$(wildcard .make/scripts/swift-mk-trace.sh))
ifneq ($(strip $(SWIFT_MK_DEV_DIR)),)
ifneq ($(wildcard $(call swift_mk_path,$(SWIFT_MK_DEV_DIR)/scripts/swift-mk-trace.sh)),)
SWIFT_MK_TRACE_SCRIPT := $(SWIFT_MK_DEV_DIR)/scripts/swift-mk-trace.sh
endif
endif
ifneq ($(strip $(SWIFT_MK_TRACE_SCRIPT)),)
ifeq ($(strip $(TRACEPARENT)),)
# The parse-time shell command does not interpolate caller-supplied
# TRACEPARENT.
SWIFT_MK_TRACE_RESULT := $(shell bash "$(SWIFT_MK_TRACE_SCRIPT)")
ifeq ($(word 1,$(SWIFT_MK_TRACE_RESULT)),ok)
TRACEPARENT := $(word 2,$(SWIFT_MK_TRACE_RESULT))
TRACE_ID := $(word 3,$(SWIFT_MK_TRACE_RESULT))
SPAN_ID := $(word 4,$(SWIFT_MK_TRACE_RESULT))
SWIFT_MK_TRACE_ID := $(TRACE_ID)
SWIFT_MK_SPAN_ID := $(SPAN_ID)
endif
else
# Reuse the existing make variables without shell interpolation of TRACEPARENT.
# A caller can supply TRACEPARENT without separate trace and span identifiers.
TRACE_ID := $(if $(strip $(TRACE_ID)),$(TRACE_ID),$(word 2,$(subst -, ,$(TRACEPARENT))))
SPAN_ID := $(if $(strip $(SPAN_ID)),$(SPAN_ID),$(word 3,$(subst -, ,$(TRACEPARENT))))
SWIFT_MK_TRACE_ID := $(TRACE_ID)
SWIFT_MK_SPAN_ID := $(SPAN_ID)
endif
export TRACEPARENT TRACE_ID SPAN_ID SWIFT_MK_TRACE_ID SWIFT_MK_SPAN_ID
endif

SWIFT_MK_ENTRY_MAKEFILE := $(firstword $(MAKEFILE_LIST))
SWIFT_MK_ENTRY_BASENAME := $(notdir $(SWIFT_MK_ENTRY_MAKEFILE))
SWIFT_MK_RECURSIVE_MAKE := $(MAKE)
SWIFT_MK_RECURSIVE_MAKE_ARGS :=
ifeq ($(filter Makefile makefile GNUmakefile,$(SWIFT_MK_ENTRY_BASENAME)),)
SWIFT_MK_RECURSIVE_MAKE_ARGS := -f $(SWIFT_MK_ENTRY_MAKEFILE)
endif

SWIFT_MK_SELF := $(lastword $(MAKEFILE_LIST))
SWIFT_MK_SELF_DIR := $(abspath $(dir $(SWIFT_MK_SELF)))

# SwiftPM derives a path dependency's identity from its directory basename.
# A Tools manifest using `package: "swift-makefile"` requires that identity.
# A checkout with a different basename fails to resolve that dependency.
# The normalization symlink supplies the required basename.
# The basename guard avoids linking an already-normalized symlink to itself.
ifneq ($(strip $(SWIFT_MK_DEV_DIR)),)
ifneq ($(shell basename "$(SWIFT_MK_DEV_DIR)"),swift-makefile)
override SWIFT_MK_DEV_DIR := $(shell dev_dir=$$(cd "$(SWIFT_MK_DEV_DIR)" && pwd -P) && mkdir -p "$(CURDIR)/.make/dev" && ln -sfn "$$dev_dir" "$(CURDIR)/.make/dev/swift-makefile" && printf '%s' "$(CURDIR)/.make/dev/swift-makefile")
ifeq ($(SWIFT_MK_DEV_DIR),)
$(error swift-makefile could not resolve SWIFT_MK_DEV_DIR)
endif
endif
endif

# A nested Tools package can fail to resolve its repository path dependency
# when a worktree basename differs from the package identity in its manifest.
# The self-reference uses `.package(path: "../.make/dev/<name>")`.
# The value of <name> is the parent directory name of Git's common directory.
# Linked worktrees share that common directory.
# The self-reference does not require an environment variable.
# The swiftcheck-extra `fragile_package_path` rule requires the self-reference
# symlink instead of a bare `..`.
#
# The top-level guard prevents the self-reference from targeting a subdirectory.
# Recursive `make -C <subdir>` uses the repository's common directory with
# CURDIR set to the subdirectory. A self-reference created under the
# subdirectory could replace the SWIFT_MK_DEV_DIR symlink when the names match.
SWIFT_MK_REPO_NAME := $(shell common=$$(git -C "$(CURDIR)" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && basename "$$(dirname "$$common")")
SWIFT_MK_GIT_TOPLEVEL := $(shell git -C "$(CURDIR)" rev-parse --show-toplevel 2>/dev/null)
ifneq ($(strip $(SWIFT_MK_REPO_NAME)),)
ifeq ($(CURDIR),$(SWIFT_MK_GIT_TOPLEVEL))
SWIFT_MK_SELF_LINK := $(shell mkdir -p "$(CURDIR)/.make/dev" && ln -sfn "$(CURDIR)" "$(CURDIR)/.make/dev/$(SWIFT_MK_REPO_NAME)" && printf '%s' "$(CURDIR)/.make/dev/$(SWIFT_MK_REPO_NAME)")
endif
endif

SWIFT_MK_LOCAL_SCRIPT_DIR := $(if $(strip $(SWIFT_MK_DEV_DIR)),$(SWIFT_MK_DEV_DIR)/scripts,$(SWIFT_MK_SELF_DIR)/scripts)
SWIFT_MK_FETCHED_SCRIPT_DIR := $(CURDIR)/.make/scripts
SWIFT_MK_HELPER_DIR := $(if $(wildcard $(call swift_mk_path,$(SWIFT_MK_LOCAL_SCRIPT_DIR)/swift-mk-build.sh)),$(SWIFT_MK_LOCAL_SCRIPT_DIR),$(SWIFT_MK_FETCHED_SCRIPT_DIR))
SWIFT_MK_FETCH_SCRIPT := $(SWIFT_MK_HELPER_DIR)/swift-mk-fetch-one.sh
SWIFT_MK_BIN ?= $(CURDIR)/.make/swift-mk
SWIFT_MK_LOCAL_NOTICES := $(if $(strip $(SWIFT_MK_DEV_DIR)),$(SWIFT_MK_DEV_DIR)/notices.txt,$(SWIFT_MK_SELF_DIR)/notices.txt)
SWIFT_MK_NOTICES_FILE := $(if $(wildcard $(call swift_mk_path,$(SWIFT_MK_LOCAL_NOTICES))),$(SWIFT_MK_LOCAL_NOTICES),$(CURDIR)/.make/notices.txt)

# The snapshot recipe extracts every engine file from one tarball at SWIFT_MK_API_REF.
# The public codeload fallback does not require gh authentication.
# Only curl captures response headers, so a successful gh fetch produces an
# empty ETag in the snapshot marker.
#
# The recipe exits before renaming .make if downloading, extracting,
# checking required assets, or copying the stage into .make.next fails.
# The required-asset check does not establish snapshot completeness.
# The recipe uses find with cp -R to copy logs, build.lock, swift-mk,
# swift-mk.key, swift-mk.release-tag, libIndexStore.dylib, *.bundle,
# swift-mk-build, dev, and *.log from .make into .make.next without checking
# find's exit status.
#
# Consumers with bootstrap.mk versions that predate the helper require this
# inline shell before the swift-mk binary or a fetched script exists.
define _swift_mk_snapshot_commands
	stage_root=$$(mktemp -d) || exit 1; \
	stage_dir="$$stage_root/tree"; \
	ok=""; \
	if command -v gh >/dev/null 2>&1 && gh api "repos/$(SWIFT_MK_API_REPO)/tarball/$(SWIFT_MK_API_REF)" > "$$stage_root/snapshot.tar.gz" 2>"$$stage_root/err" && [ -s "$$stage_root/snapshot.tar.gz" ]; then \
		ok=1; \
	elif curl -fsSL --connect-timeout 5 --max-time 60 -D "$$stage_root/headers" "$(SWIFT_MK_CODELOAD_BASE)/$(SWIFT_MK_API_REPO)/tar.gz/$(SWIFT_MK_API_REF)" -o "$$stage_root/snapshot.tar.gz" 2>"$$stage_root/err" && [ -s "$$stage_root/snapshot.tar.gz" ]; then \
		ok=1; \
	fi; \
	if [ -z "$$ok" ]; then cat "$$stage_root/err" >&2 2>/dev/null || true; rm -rf "$$stage_root"; exit 1; fi; \
	mkdir -p "$$stage_dir" || { rm -rf "$$stage_root"; exit 1; }; \
	if ! tar -xz --strip-components=1 -C "$$stage_dir" -f "$$stage_root/snapshot.tar.gz" 2>>"$$stage_root/err"; then cat "$$stage_root/err" >&2 2>/dev/null || true; rm -rf "$$stage_root"; exit 1; fi; \
	if [ ! -f "$$stage_dir/Package.swift" ] || [ ! -f "$$stage_dir/swift.mk" ] || [ ! -f "$$stage_dir/scripts/swift-mk-build.sh" ]; then \
		printf "%s\n" "error: fetched snapshot is missing a required asset" >&2; rm -rf "$$stage_root"; exit 1; \
	fi; \
	printf 'ref=%s\netag=%s\ntimestamp=%s\n' "$(SWIFT_MK_API_REF)" "$$(awk 'tolower($$1) == "etag:" { print $$2 }' "$$stage_root/headers" 2>/dev/null | tr -d '\r' | tail -n 1)" "$$(date +%s)" > "$$stage_dir/.swift-mk-snapshot-ref"; \
	rm -rf .make.next .make.previous 2>>"$$stage_root/err" || { cat "$$stage_root/err" >&2 2>/dev/null || true; rm -rf "$$stage_root"; exit 1; }; \
	mkdir -p .make.next || { rm -rf "$$stage_root"; exit 1; }; \
	if [ -d .make ]; then \
		find .make -mindepth 1 -maxdepth 1 \( -name logs -o -name build.lock -o -name swift-mk -o -name swift-mk.key -o -name swift-mk.release-tag -o -name libIndexStore.dylib -o -name '*.bundle' -o -name swift-mk-build -o -name dev -o -name '*.log' \) -exec cp -R {} .make.next/ \; ; \
	fi; \
	if ! cp -R "$$stage_dir/." .make.next/ 2>>"$$stage_root/err"; then cat "$$stage_root/err" >&2 2>/dev/null || true; rm -rf .make.next "$$stage_root"; exit 1; fi; \
	rm -rf "$$stage_root"; \
	if [ -d .make ]; then mv .make .make.previous || exit 1; fi; \
	if ! mv .make.next .make; then if [ -d .make.previous ]; then mv .make.previous .make; fi; exit 1; fi; \
	rm -rf .make.previous
endef

# The parse-time $(shell) captures stdout for the ok/fail result.
# A tee pipeline under /bin/sh without pipefail could mask a fetch failure
# with tee's exit status.
# The $(info) heading reports progress during the otherwise-silent fetch.
# The wrapper records the fetch transcript in .make/swift-mk-snapshot.log
# for failure diagnosis.
define swift_mk_snapshot
$(info swift-mk: fetching engine snapshot $(SWIFT_MK_API_REF) (cold fetch, a few seconds))$(if $(filter ok,$(shell mkdir -p .make && if $(call _swift_mk_snapshot_commands) > .make/swift-mk-snapshot.log 2>&1; then printf ok; else printf fail; fi)),,$(error swift-makefile failed to fetch the engine snapshot for $(SWIFT_MK_API_REF); see .make/swift-mk-snapshot.log))
endef

define swift-mk-fetch-path
$(if $(filter ok,$(shell mkdir -p .make && if bash "$(SWIFT_MK_FETCH_SCRIPT)" "$(1)" "$(2)" "$(SWIFT_MK_DEV_DIR)" > .make/swift-mk-fetch.log; then printf ok; else printf fail; fi)),,$(error swift-makefile failed to fetch $(1)))
endef

define swift-mk-require-one
$(if $(wildcard $(1)),,$(error swift-makefile expected $(1); the engine snapshot is incomplete))
endef

# Consumer mode extracts the whole engine into .make as a flat SwiftPM package
# containing Package.swift, Sources, scripts, and swiftcheck.
# The build compiles that package. The snapshot includes new engine sources
# and selected SWIFT_MK_MODULES without a per-file manifest.
# Dev-dir mode excludes snapshot extraction when the checkout provides
# swift-mk-build.sh because SWIFT_MK_HELPER_DIR selects the checkout.
# The build reads the checkout directly.
#
# A bare-ref marker lacks the ETag recorded by the helper.
# A consumer with a bare-ref marker and no bootstrap helper requires exactly
# one snapshot re-extraction to install the helper.
SWIFT_MK_SNAPSHOT_HELPER := .make/scripts/swift-mk-bootstrap.sh
# Make automatically exports only environment-origin variables to $(shell)
# children. Later export statements do not affect this immediate call.
# Explicit assignments supply Makefile and command-line values instead of
# allowing the helper to use defaults.
# GITHUB_ACTIONS and GITHUB_RUN_ID also need explicit assignments to preserve
# the helper's CI rule when callers set them as make variables.
define swift_mk_run_snapshot_helper
$(if $(filter ok,$(shell SWIFT_MK_SNAPSHOT_FRESH="$(1)" SWIFT_MK_API_REPO="$(SWIFT_MK_API_REPO)" SWIFT_MK_API_REF="$(SWIFT_MK_API_REF)" SWIFT_MK_API_REF_PINNED="$(SWIFT_MK_API_REF_PINNED)" SWIFT_MK_BUILD_REPO="$(SWIFT_MK_BUILD_REPO)" SWIFT_MK_MODULES="$(SWIFT_MK_MODULES)" SWIFT_MK_CODELOAD_BASE="$(SWIFT_MK_CODELOAD_BASE)" SWIFT_MK_DEV_DIR="$(SWIFT_MK_DEV_DIR)" _SWIFT_MK_PROVISIONED="$(_SWIFT_MK_PROVISIONED)" GITHUB_ACTIONS="$(GITHUB_ACTIONS)" GITHUB_RUN_ID="$(GITHUB_RUN_ID)" bash "$(SWIFT_MK_SNAPSHOT_HELPER)" >&2 && printf ok)),,$(error swift-makefile failed to provision the engine snapshot))
endef
SWIFT_MK_SNAPSHOT_CURRENT := $(shell if [ -f .make/Package.swift ] && grep -q '^etag=..*' .make/.swift-mk-snapshot-ref 2>/dev/null; then printf 1; fi)
ifeq ($(SWIFT_MK_HELPER_DIR),$(SWIFT_MK_FETCHED_SCRIPT_DIR))
ifeq ($(strip $(_SWIFT_MK_PROVISIONED)),1)
SWIFT_MK_SNAPSHOT := $(call swift-mk-require-one,.make/Package.swift)
else ifneq ($(wildcard $(SWIFT_MK_SNAPSHOT_HELPER)),)
# The installed helper validates snapshots and selects release mode before
# the binary resolver runs.
SWIFT_MK_SNAPSHOT := $(call swift_mk_run_snapshot_helper,)
else ifneq ($(strip $(SWIFT_MK_SNAPSHOT_CURRENT)),1)
# Older bootstrap.mk copies fetch swift.mk without running the helper.
# The first extraction installs the helper. Running it in this parse records
# any selected release before the first binary resolve.
SWIFT_MK_SNAPSHOT := $(call swift_mk_snapshot)$(call swift_mk_run_snapshot_helper,1)
endif
endif

SWIFT_MK_MODULES ?=

# Each selected module must use .make/$(m) because the include directive reads
# that path. Snapshot extraction preserves engine module filenames.
# Existing modules require no per-module fetch.
# fetch-one handles missing modules in dev-dir mode and modules absent from a
# snapshot. Dev-dir mode with checkout build scripts does not extract a snapshot.
# swift-mk-fetch-path copies modules from SWIFT_MK_DEV_DIR in dev-dir mode
# and downloads modules otherwise.
# The consumer's small module selection does not require a manifest of engine
# sources when a missing module needs fetching.
ifeq ($(strip $(_SWIFT_MK_PROVISIONED)),1)
SWIFT_MK_FETCHED_MODULES := $(foreach m,$(SWIFT_MK_MODULES),$(call swift-mk-require-one,.make/$(m)))
else
SWIFT_MK_FETCHED_MODULES := $(foreach m,$(SWIFT_MK_MODULES),$(if $(wildcard .make/$(m)),,$(call swift-mk-fetch-path,$(m),.make/$(m))))
endif

SWIFT_MK_SWIFTLINT_CONFIG ?= .make/swiftlint.yml
SWIFT_MK_SWIFT_FORMAT_CONFIG ?= .make/swift-format.json
SWIFT_MK_PERIPHERY_CONFIG ?= .make/periphery.yml

# The tools use the shared fetched configs instead of a consumer's local
# .swiftlint.yml, .swift-format, and .periphery.yml.
# Top-level make warns once per ignored local config when
# SWIFT_MK_ALLOW_LOCAL_CONFIGS is empty.
SWIFT_MK_ALLOW_LOCAL_CONFIGS ?=
ifeq ($(strip $(SWIFT_MK_ALLOW_LOCAL_CONFIGS)),)
ifeq ($(MAKELEVEL),0)
ifneq ($(wildcard .swiftlint.yml),)
ifneq ($(abspath $(SWIFT_MK_SWIFTLINT_CONFIG)),$(abspath .swiftlint.yml))
$(warning swift-makefile: local .swiftlint.yml is ignored; shared SwiftLint config is $(SWIFT_MK_SWIFTLINT_CONFIG))
endif
endif
ifneq ($(wildcard .swift-format),)
ifneq ($(abspath $(SWIFT_MK_SWIFT_FORMAT_CONFIG)),$(abspath .swift-format))
$(warning swift-makefile: local .swift-format is ignored; shared swift-format config is $(SWIFT_MK_SWIFT_FORMAT_CONFIG))
endif
endif
ifneq ($(wildcard .periphery.yml),)
ifneq ($(abspath $(SWIFT_MK_PERIPHERY_CONFIG)),$(abspath .periphery.yml))
$(warning swift-makefile: local .periphery.yml is ignored; shared Periphery config is $(SWIFT_MK_PERIPHERY_CONFIG))
endif
endif
endif
endif
# swift-mk controls the OSV policy.
# The audit gate reads only the shared fetched .make/osv-scanner.toml.
# The override directives prevent consumers from changing the config path or
# scanner arguments through command-line assignments or environment variables.
# LINT_GATES uses the same override restriction.
# The audit gate has no root-osv-scanner.toml fallback.
# swift-makefile's osv-scanner.toml defines every exception.
override SWIFT_MK_OSV_CONFIG := .make/osv-scanner.toml
# swift-mk fetches shared tool pins into .config/mise/conf.d/ because mise
# automatically loads every file in that documented additive directory and has
# no environment variable for an arbitrary config path.
# Consumers exclude the fetched file from Git and delete their root mise.toml
# and .tool-versions pins.
SWIFT_MK_MISE_CONFIG ?= .config/mise/conf.d/swift-mk.toml

# swift-mk renders file-header macros in Xcode's default directory.
# XCODE_TEMPLATE_DIR can select a project's xcshareddata directory for a
# per-project header.
# swift-mk reads the git identity itself.
XCODE_TEMPLATE_DIR ?= $(HOME)/Library/Developer/Xcode/UserData

# The $(if $(wildcard ...)) guard skips per-file fetches during a warm parse.
# The snapshot includes these configs.
# install_renamed_configs copies the configs to their renamed targets.
# The dev-dir mode never extracts a snapshot.
# swift-mk-fetch-path runs in dev-dir mode and when a snapshot lacks one of
# these files, the same two cases swift-mk-fetch-path already existed for.
ifeq ($(strip $(_SWIFT_MK_PROVISIONED)),1)
SWIFT_MK_FETCHED_SWIFTLINT := $(call swift-mk-require-one,$(SWIFT_MK_SWIFTLINT_CONFIG))
SWIFT_MK_FETCHED_SWIFT_FORMAT := $(call swift-mk-require-one,$(SWIFT_MK_SWIFT_FORMAT_CONFIG))
SWIFT_MK_FETCHED_PERIPHERY := $(call swift-mk-require-one,$(SWIFT_MK_PERIPHERY_CONFIG))
else
SWIFT_MK_FETCHED_SWIFTLINT := $(if $(wildcard $(SWIFT_MK_SWIFTLINT_CONFIG)),,$(call swift-mk-fetch-path,.swiftlint.yml,$(SWIFT_MK_SWIFTLINT_CONFIG)))
SWIFT_MK_FETCHED_SWIFT_FORMAT := $(if $(wildcard $(SWIFT_MK_SWIFT_FORMAT_CONFIG)),,$(call swift-mk-fetch-path,.swift-format,$(SWIFT_MK_SWIFT_FORMAT_CONFIG)))
SWIFT_MK_FETCHED_PERIPHERY := $(if $(wildcard $(SWIFT_MK_PERIPHERY_CONFIG)),,$(call swift-mk-fetch-path,.periphery.yml,$(SWIFT_MK_PERIPHERY_CONFIG)))
endif
ifeq ($(strip $(_SWIFT_MK_PROVISIONED)),1)
SWIFT_MK_FETCHED_OSV := $(call swift-mk-require-one,$(SWIFT_MK_OSV_CONFIG))
else
SWIFT_MK_FETCHED_OSV := $(if $(wildcard $(SWIFT_MK_OSV_CONFIG)),,$(call swift-mk-fetch-path,osv-scanner.toml,$(SWIFT_MK_OSV_CONFIG)))
endif

# swift.mk fetches the shared mise config instead of the consumer's tracked
# bootstrap.mk. swift.mk does not replace an existing config.
# The top-level make fetches a missing config once before the engine starts
# inner builds with _SWIFT_MK_PROVISIONED=1.
# Provisioned sub-makes require the config at $(SWIFT_MK_MISE_CONFIG).
# A provisioned make reports an incomplete engine snapshot when the config
# is missing.
ifneq ($(wildcard $(SWIFT_MK_MISE_CONFIG)),)
SWIFT_MK_FETCHED_MISE := 1
else ifeq ($(strip $(_SWIFT_MK_PROVISIONED)),1)
SWIFT_MK_FETCHED_MISE := $(call swift-mk-require-one,$(SWIFT_MK_MISE_CONFIG))
else
SWIFT_MK_FETCHED_MISE := $(call swift-mk-fetch-path,mise.toml,$(SWIFT_MK_MISE_CONFIG))
endif

SWIFTLINT ?= swiftlint
SWIFTLINT_FLAGS ?= --config $(SWIFT_MK_SWIFTLINT_CONFIG) --reporter xcode
SWIFTLINT_TARGETS ?= Sources Tests Package.swift
SWIFTLINT_BASELINE ?= .swiftlint-baseline.jsonl
# The lint runner skips untracked files (generated output and scratch files)
# through its git-ignore filter instead of a path pattern.
# A path pattern could silently exclude a tracked file in a matching
# directory from linting.
# Repositories can add explicit path patterns through SWIFTLINT_EXCLUDE_PATHS.
SWIFTLINT_DEFAULT_EXCLUDE_PATHS ?=
SWIFTLINT_EXCLUDE_PATHS ?=
SWIFTLINT_BASELINE_SCOPE_PATTERN ?=
RULE ?=

SWIFT_FORMAT ?= xcrun swift-format
SWIFT_FORMAT_TARGETS ?= $(SWIFTLINT_TARGETS)

COMPLEXITY_RULES ?= cyclomatic_complexity,function_body_length,closure_body_length,file_length,type_body_length,function_parameter_count,large_tuple,nesting,todo
SWIFTLINT_COMPLEXITY_BASELINE ?= .swiftlint-complexity-baseline.jsonl

PERIPHERY ?= periphery
PERIPHERY_ARGS ?= scan --config $(SWIFT_MK_PERIPHERY_CONFIG) --strict
PERIPHERY_BASELINE ?= .periphery-baseline.jsonl
PERIPHERY_DEFAULT_EXCLUDE_PATHS ?=
PERIPHERY_EXCLUDE_PATHS ?=

OSV_SCANNER ?= osv-scanner
# The audit discovers lockfiles with `git ls-files --exclude-standard` and
# passes each lockfile as an -L path without --recursive.
# The scanner does not walk trees excluded by core.excludesFile.
override OSV_SCANNER_ARGS := --allow-no-lockfiles --config $(SWIFT_MK_OSV_CONFIG)

LINT_CONCURRENCY ?= auto

SWIFT_MK_XCODE_VERSION_MAJOR := $(shell xcodebuild_path=$$(command -v xcodebuild || printf ''); if [ -n "$$xcodebuild_path" ]; then version_output=$$("$$xcodebuild_path" -version 2>/dev/null); printf '%s\n' "$$version_output" | awk '/^Xcode / { split($$2, version_parts, "."); print version_parts[1]; exit }'; else printf 0; fi)
SWIFT_MK_SWIFT_CACHE ?= auto
SWIFT_MK_SWIFTPM_CACHE ?= $(SWIFT_MK_SWIFT_CACHE)
SWIFT_MK_XCODE_CACHE ?= $(SWIFT_MK_SWIFT_CACHE)
SWIFT_MK_XCODE_CACHE_DIAGNOSTICS ?= false
# SwiftPM cache diagnostics emit a remark with the output and cache key for
# each cached compile. The engine reads the setting from the environment.
# GNU make exports command-line assignments automatically.
# swift.mk exports this setting for consumer Makefile assignments.
SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS ?= false
SWIFT_MK_XCODE_CACHE_AUTO_ENABLED := $(shell awk 'BEGIN { version = "$(SWIFT_MK_XCODE_VERSION_MAJOR)" + 0; if (version >= 26) print "YES"; else print "NO"; }')
SWIFT_MK_XCODE_CACHE_ENABLED := NO
ifneq ($(filter $(SWIFT_MK_XCODE_CACHE),1 true TRUE yes YES on ON),)
SWIFT_MK_XCODE_CACHE_ENABLED := YES
else ifneq ($(filter $(SWIFT_MK_XCODE_CACHE),0 false FALSE no NO off OFF),)
SWIFT_MK_XCODE_CACHE_ENABLED := NO
else ifneq ($(filter $(SWIFT_MK_XCODE_CACHE),auto AUTO),)
SWIFT_MK_XCODE_CACHE_ENABLED := $(SWIFT_MK_XCODE_CACHE_AUTO_ENABLED)
endif
# Prefix mapping removes absolute SDK, toolchain, and source-root path prefixes
# from compilation-cache keys. Cache entries hit on another machine or continuous
# integration runner when the checkout path differs.
# Without prefix mapping, cache restores miss when absolute SDK, toolchain,
# or source-root paths differ between runners.
# SWIFT_MK_XCODE_CACHE_PREFIX_MAP=0 disables mapping without disabling the local
# cache if a path-sensitive input, such as a bridging header, regresses.
SWIFT_MK_XCODE_CACHE_PREFIX_MAP ?= $(SWIFT_MK_XCODE_CACHE)
SWIFT_MK_XCODE_CACHE_PREFIX_MAP_ENABLED := NO
ifneq ($(filter $(SWIFT_MK_XCODE_CACHE_PREFIX_MAP),1 true TRUE yes YES on ON),)
SWIFT_MK_XCODE_CACHE_PREFIX_MAP_ENABLED := YES
else ifneq ($(filter $(SWIFT_MK_XCODE_CACHE_PREFIX_MAP),0 false FALSE no NO off OFF),)
SWIFT_MK_XCODE_CACHE_PREFIX_MAP_ENABLED := NO
else ifneq ($(filter $(SWIFT_MK_XCODE_CACHE_PREFIX_MAP),auto AUTO),)
SWIFT_MK_XCODE_CACHE_PREFIX_MAP_ENABLED := $(SWIFT_MK_XCODE_CACHE_AUTO_ENABLED)
endif
SWIFT_MK_XCODE_CACHE_DIAGNOSTICS_ENABLED := NO
ifneq ($(filter $(SWIFT_MK_XCODE_CACHE_DIAGNOSTICS),1 true TRUE yes YES on ON),)
SWIFT_MK_XCODE_CACHE_DIAGNOSTICS_ENABLED := YES
endif
SWIFT_MK_XCODEBUILD_ARGS := $(strip $(if $(filter YES,$(SWIFT_MK_XCODE_CACHE_ENABLED)),COMPILATION_CACHE_ENABLE_CACHING=YES $(if $(filter YES,$(SWIFT_MK_XCODE_CACHE_PREFIX_MAP_ENABLED)),SWIFT_ENABLE_PREFIX_MAPPING=YES CLANG_ENABLE_PREFIX_MAPPING=YES,) $(if $(filter YES,$(SWIFT_MK_XCODE_CACHE_DIAGNOSTICS_ENABLED)),COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES,),))
SWIFT_MK_XCODEBUILD_NO_CACHE_ARGS := COMPILATION_CACHE_ENABLE_CACHING=NO COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=NO
# Xcode consumers use this DerivedData path for `xcodebuild -derivedDataPath`.
# The dead-code gate reads the index store from this path.
# The shared path makes coverage analysis deterministic across repositories.
SWIFT_MK_DERIVED_DATA ?= .derived-data
# Some consumers use relative DerivedData values such as BUILD_DIR=build.
# xcodebuild resolves build settings from relative DerivedData values against a
# base other than the consumer working directory. A relative dead-code OBJROOT
# resolves against each SwiftPM package's source root. The consumer's `rm -rf`
# cannot clear coverage intermediates inside the shared SwiftPM clone.
# The absolute exported path prevents relative-path errors in make and Swift readers.
# The `override` assignment normalizes relative command-line values (a plain `:=`
# loses to a command-line assignment), matching the `override LINT_GATES` hardening
# pattern. abspath resolves relative values against CURDIR without reading
# the filesystem.
override SWIFT_MK_DERIVED_DATA := $(abspath $(if $(strip $(SWIFT_MK_DERIVED_DATA)),$(SWIFT_MK_DERIVED_DATA),.derived-data))
# Worktrees and clones under one cache root can reuse build caches.
# DerivedData defaults to a checkout-specific path to separate build output.
# Pool builds use SWIFT_MK_POOL_LOCAL_CACHE for write-heavy package support
# and module-cache state. The SwiftPM clone directory remains on the shared mount.
SWIFT_MK_CACHE_ROOT ?= $(HOME)/Library/Caches/swift-mk
SWIFT_MK_MODULE_CACHE ?= $(SWIFT_MK_CACHE_ROOT)/ModuleCache
SWIFT_MK_SPM_CACHE ?= $(SWIFT_MK_CACHE_ROOT)/SourcePackages
export SWIFT_MK_MODULE_CACHE
export SWIFT_MK_SPM_CACHE
export SWIFT_MK_POOL
export SWIFT_MK_POOL_LOCAL_CACHE
# Xcode uses an LLVM content-addressed compilation cache (CAS).
# The store defaults outside DerivedData to survive dead-code coverage cleanup.
# Its content-addressed results support reuse across worktrees and clones.
# The toolchain sets COMPILATION_CACHE_CAS_PATH from SWIFT_MK_XCODE_CACHE_PATH.
# The value `off` selects Xcode's default store inside DerivedData.
SWIFT_MK_XCODE_CACHE_PATH ?= $(SWIFT_MK_CACHE_ROOT)/CompilationCache
export SWIFT_MK_XCODE_CACHE_PATH
# SwiftPM uses a shared LLVM content-addressed compilation cache outside DerivedData.
# Consumers can relocate the store with SWIFT_MK_SWIFTPM_CACHE_PATH.
# The engine enables caching without a consumer opt-out.
# The values off, none, 0, and disabled select the default store.
SWIFT_MK_SWIFTPM_CACHE_PATH ?= $(SWIFT_MK_CACHE_ROOT)/SwiftPMCompilationCache
export SWIFT_MK_SWIFTPM_CACHE_PATH
# SwiftPM compilation caching requires -explicit-module-build with -cache-compile-job.
# The engine enables caching without a consumer opt-in or opt-out on supported toolchains.
# The version fallback handles missing frontend help text because Swift 6.3
# introduced `swift build` compilation caching.
SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED := $(shell sc=$$(command -v swiftc 2>/dev/null || true); if [ -z "$$sc" ]; then printf 'NO'; elif "$$sc" -frontend -help-hidden 2>&1 | grep -q -- '-cache-compile-job'; then printf 'YES'; else v=$$("$$sc" -version 2>&1 | sed -n 's/.*Swift version \([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p'); set -- $$v; maj=$${1:-0}; min=$${2:-0}; if [ "$$maj" -gt 6 ] || { [ "$$maj" -eq 6 ] && [ "$$min" -ge 3 ]; }; then printf 'YES'; else printf 'NO'; fi; fi)
export SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED
# Apple Clang caches C++ compilation jobs in the same LLVM CAS store when the
# active compiler supports both -fcache-compile-job and -fdepscan=inline.
SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED := $(shell cc=$$(command -v clang 2>/dev/null || true); if [ -n "$$cc" ] && "$$cc" -cc1 -help 2>&1 | grep -q -- '-fcache-compile-job' && "$$cc" --help-hidden 2>&1 | grep -q -- '-fdepscan='; then printf 'YES'; else printf 'NO'; fi)
export SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED
# `toolchain generate` uses the exported path for Xcode.app's DerivedData.
export SWIFT_MK_DERIVED_DATA
SWIFT_MK_SWIFTPM_CACHE_ENABLED := NO
ifneq ($(filter $(SWIFT_MK_SWIFTPM_CACHE),1 true TRUE yes YES on ON auto AUTO),)
SWIFT_MK_SWIFTPM_CACHE_ENABLED := YES
else ifneq ($(filter $(SWIFT_MK_SWIFTPM_CACHE),0 false FALSE no NO off OFF),)
SWIFT_MK_SWIFTPM_CACHE_ENABLED := NO
endif
SWIFT_MK_SWIFTPM_CACHE_ARGS_AUTO := $(if $(filter YES,$(SWIFT_MK_SWIFTPM_CACHE_ENABLED)),$(shell swift_path=$$(command -v swift || printf ''); if [ -n "$$swift_path" ]; then build_help=$$("$$swift_path" build --help || true); args=""; printf '%s\n' "$$build_help" | grep -q -- '--enable-dependency-cache' && args="$$args --enable-dependency-cache"; printf '%s\n' "$$build_help" | grep -q -- '--enable-build-manifest-caching' && args="$$args --enable-build-manifest-caching"; printf '%s\n' "$$build_help" | grep -q -- '--manifest-cache' && args="$$args --manifest-cache shared"; printf '%s\n' "$$args" | awk '{$$1=$$1; print}'; fi),)
SWIFT_MK_SWIFTPM_CACHE_ARGS ?= $(SWIFT_MK_SWIFTPM_CACHE_ARGS_AUTO)

SWIFT_MK_GATE_TOKEN_CMD ?= curl -fsSL "https://en.wikipedia.org/api/rest_v1/feed/featured/$$(date -u +%Y/%m/%d)" | jq -r '.tfa.titles.canonical'
BYPASS_LINT ?=
BYPASS_CONFIRM ?=
BYPASS_TOKEN_CMD ?= $(SWIFT_MK_GATE_TOKEN_CMD)
BASELINE_CONFIRM ?=
BASELINE_TOKEN ?=
BASELINE_TOKEN_CMD ?= $(SWIFT_MK_GATE_TOKEN_CMD)
BASELINE_UPDATE_MODE ?= sync

# Xcode app consumers use the toolchain instead of invoking native build tools.
SWIFT_XCODE_SCHEME ?=
SWIFT_XCODE_GENERATOR ?= tuist
SWIFT_XCODE_CONFIGURATION ?= Debug
# The engine coverage xcconfig sets ONLY_ACTIVE_ARCH=YES so the dead-code
# coverage build avoids the cross-arch module race that a universal
# build-for-testing hits on a multi-module test target.
SWIFT_XCODE_COVERAGE_CONFIGURATION ?= Debug
SWIFT_XCODE_WORKSPACE ?=
SWIFT_XCODE_PROJECT ?=
SWIFT_XCODE_BUILD_SETTINGS ?=
SWIFT_XCODE_ALLOW_PROVISIONING_UPDATES ?= 0
SWIFT_XCODE_PROVISIONING_ARG := $(if $(filter 1,$(SWIFT_XCODE_ALLOW_PROVISIONING_UPDATES)),--allow-provisioning-updates)
SWIFT_XCODE_PREBUILD_CMD ?=
ifneq ($(strip $(SWIFT_XCODE_SCHEME)),)
SWIFT_XCODE_CONTAINER_ARG := $(if $(filter xcodegen,$(SWIFT_XCODE_GENERATOR)),--project $(SWIFT_XCODE_PROJECT),--workspace $(SWIFT_XCODE_WORKSPACE))
# Tuist generation requires resolved external SwiftPM packages.
# The xcodegen install operation does not perform any work.
SWIFT_GENERATE_CMD ?= "$(SWIFT_MK_BIN)" toolchain install --generator $(SWIFT_XCODE_GENERATOR) && "$(SWIFT_MK_BIN)" toolchain generate --generator $(SWIFT_XCODE_GENERATOR)
SWIFT_BUILD_CMD ?= "$(SWIFT_MK_BIN)" toolchain build --generator $(SWIFT_XCODE_GENERATOR) $(SWIFT_XCODE_CONTAINER_ARG) --scheme $(SWIFT_XCODE_SCHEME) --configuration $(SWIFT_XCODE_CONFIGURATION) --derived-data-path $(SWIFT_MK_DERIVED_DATA) $(SWIFT_XCODE_PROVISIONING_ARG) $(SWIFT_XCODE_BUILD_SETTINGS) $(SWIFT_MK_XCODEBUILD_ARGS)
# Hybrid consumers can run SwiftPM tests independently of the Xcode generator.
# SwiftPM tests avoid Tuist's static-framework integration when that integration
# omits internal C-target module maps.
SWIFT_TEST_MODE ?= xcode
ifeq ($(strip $(SWIFT_TEST_MODE)),spm)
SWIFT_TEST_CMD ?= "$(SWIFT_MK_BIN)" toolchain swiftpm test
else
SWIFT_TEST_CMD ?= "$(SWIFT_MK_BIN)" toolchain test --generator $(SWIFT_XCODE_GENERATOR) $(SWIFT_XCODE_CONTAINER_ARG) --scheme $(SWIFT_XCODE_SCHEME) --configuration Debug --derived-data-path $(SWIFT_MK_DERIVED_DATA) $(SWIFT_XCODE_PROVISIONING_ARG) $(SWIFT_MK_XCODEBUILD_ARGS)
endif
endif

SWIFT_BUILD_CMD ?= "$(SWIFT_MK_BIN)" toolchain swiftpm build
SWIFT_TEST_CMD ?= "$(SWIFT_MK_BIN)" toolchain swiftpm test
SWIFT_VERIFY_BUILD_CMD ?=
SWIFT_VERIFY_TEST_CMD ?=
SWIFT_RUN_CMD ?=
SWIFT_GENERATE_CMD ?=
SWIFT_DEPLOY_CMD ?=
SWIFT_ANALYZE_CMD ?=
SWIFT_AUDIT_EXTRA_CMD ?=
SWIFT_LOG_AUDIT_CMD ?=
# The preflight check tests a consumer requirement before the build.
# The engine runs a configured ensure command after a failed check and repeats
# the check. A repeated failure stops the build. Empty commands disable preflight.
# The engine treats both commands as opaque consumer strings.
# A consumer can use CHECK 'xcrun --find <tool>' with ENSURE '"$(SWIFT_MK_BIN)" toolchain
# download-component <ComponentName>'. An empty CHECK with a set ENSURE runs
# the ensure on every invocation, so that command must be idempotent.
SWIFT_PREFLIGHT_CHECK_CMD ?=
SWIFT_PREFLIGHT_ENSURE_CMD ?=

SWIFTCHECK_EXTRA_BIN ?=
SWIFTCHECK_EXTRA_BUILD_REPO ?= $(if $(and $(SWIFT_MK_DEV_DIR),$(wildcard $(call swift_mk_path,$(SWIFT_MK_DEV_DIR)/swiftcheck/Package.swift))),$(SWIFT_MK_DEV_DIR)/swiftcheck,$(CURDIR)/.make/swiftcheck)
SWIFTCHECK_EXTRA_BUILD_PRODUCT ?= swiftcheck-extra
SWIFTCHECK_EXTRA_FLAGS ?= -no_any -no_anyobject -untyped_json -force_unwrap -force_try -silent_try -silent_catch -banned_direct_output -task_detached -sleep_in_production -fatal_exit -sensitive_log_field -missing_boundary_log -ignored_cleanup_error -missing_section_mark -unrouted_build_tooling -fragile_package_path
SWIFTCHECK_EXTRA_TARGETS ?= $(SWIFTLINT_TARGETS)
SWIFTCHECK_EXTRA_BASELINE ?= .swiftcheck-extra-baseline.jsonl
SWIFTCHECK_EXTRA_DEFAULT_EXCLUDE_PATHS ?=
SWIFTCHECK_EXTRA_EXCLUDE_PATHS ?=

# swift-makefile enforces every gate. The `override` directive prevents
# consumers from dropping, reordering, or substituting gates through make
# command-line assignments. A plain `:=` assignment permits a command-line
# `LINT_GATES=` override.
override LINT_GATES := lint-swiftlint lint-format lint-complexity lint-deadcode swiftcheck-extra $(if $(strip $(SWIFT_LOG_AUDIT_CMD)),log-audit,)

export SWIFT_MK_ROOT := $(CURDIR)
export SWIFT_MK_DEV_DIR
export SWIFT_MK_HELPER_DIR
export SWIFT_MK_RECURSIVE_MAKE
export SWIFT_MK_RECURSIVE_MAKE_ARGS
export SWIFT_MK_ENTRY_MAKEFILE
export SWIFT_MK_BASE_URL
export SWIFT_MK_API_REPO
export SWIFT_MK_API_REF
export SWIFT_MK_SWIFTLINT_CONFIG
export SWIFT_MK_SWIFT_FORMAT_CONFIG
export SWIFT_MK_PERIPHERY_CONFIG
export SWIFT_MK_OSV_CONFIG
export SWIFT_MK_MISE_CONFIG
export SWIFT_MK_BUILD_CACHE
export SWIFTLINT
export SWIFTLINT_FLAGS
export SWIFTLINT_TARGETS
export SWIFTLINT_BASELINE
export SWIFTLINT_BASELINE_SCOPE_PATTERN
export RULE
export SWIFT_MK_BIN
export SWIFT_MK_NOTICES_FILE
export SWIFTLINT_DEFAULT_EXCLUDE_PATHS
export SWIFTLINT_EXCLUDE_PATHS
export SWIFT_FORMAT
export SWIFT_FORMAT_TARGETS
export COMPLEXITY_RULES
export SWIFTLINT_COMPLEXITY_BASELINE
export PERIPHERY
export PERIPHERY_ARGS
export PERIPHERY_BASELINE
export PERIPHERY_DEFAULT_EXCLUDE_PATHS
export PERIPHERY_EXCLUDE_PATHS
export OSV_SCANNER
export OSV_SCANNER_ARGS
export LINT_CONCURRENCY
export SWIFT_MK_XCODE_VERSION_MAJOR
export SWIFT_MK_SWIFT_CACHE
export SWIFT_MK_SWIFTPM_CACHE
export SWIFT_MK_XCODE_CACHE
export SWIFT_MK_XCODE_CACHE_PREFIX_MAP
export SWIFT_MK_XCODE_CACHE_DIAGNOSTICS
export SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS
export SWIFT_MK_XCODEBUILD_ARGS
export SWIFT_MK_XCODEBUILD_NO_CACHE_ARGS
export SWIFT_XCODE_GENERATOR
export SWIFT_XCODE_COVERAGE_CONFIGURATION
export SWIFT_XCODE_BUILD_SETTINGS
export SWIFT_XCODE_PREBUILD_CMD
export SWIFT_MK_DERIVED_DATA
export SWIFT_MK_SWIFTPM_CACHE_ARGS
export LINT_GATES
export LINT_FILES
export LINT_LINE_RANGES
export BASELINE
export BASELINE_CONFIRM
export BASELINE_TOKEN
export BASELINE_TOKEN_CMD
export BASELINE_UPDATE_MODE
export BYPASS_LINT
export BYPASS_CONFIRM
export BYPASS_TOKEN_CMD
export SWIFT_MK_GATE_TOKEN_CMD
export SWIFT_BUILD_CMD
export SWIFT_VERIFY_BUILD_CMD
export SWIFT_VERIFY_TEST_CMD
# The swift-mk binary reads these signing variables for the signing xcconfig
# and the dead-code coverage build. Consumers set these as plain make variables.
# Gate recipes receive command-line variables automatically.
# Variables assigned in a consumer Makefile require an explicit export.
# A CI runner without a local xcconfig loses DEVELOPMENT_TEAM in the coverage
# build when these variables are not exported.
export CODE_SIGN_IDENTITY
export CODE_SIGN_KEYCHAIN
export CODE_SIGN_STYLE
export DEVELOPMENT_TEAM
export TUIST_DEVELOPMENT_TEAM
export SWIFT_MK_SIGN_IDENTITY
export SWIFT_MK_SIGN_KEYCHAIN
export SWIFT_MK_SIGN_TEAM
export SWIFT_MK_SIGN_STYLE
export SWIFT_MK_REQUIRE_SIGNING
export SWIFT_MK_VERIFY_XCCONFIG
# A consumer builds via Xcode when it declares a scheme or Xcode container.
# A plain SwiftPM package declares neither.
# The dead-code gate and build chokepoint use this flag instead of detecting
# project files on disk. Stray generated .xcodeproj or .xcworkspace files do
# not change build behavior.
SWIFT_MK_XCODE_BUILD := $(if $(strip $(SWIFT_XCODE_SCHEME))$(strip $(SWIFT_XCODE_WORKSPACE))$(strip $(SWIFT_XCODE_PROJECT)),1,)
export SWIFT_MK_XCODE_BUILD
export SWIFT_TEST_CMD
export SWIFT_RUN_CMD
export SWIFT_GENERATE_CMD
export SWIFT_DEPLOY_CMD
export SWIFT_ANALYZE_CMD
export SWIFT_AUDIT_EXTRA_CMD
export SWIFT_LOG_AUDIT_CMD
export SWIFT_PREFLIGHT_CHECK_CMD
export SWIFT_PREFLIGHT_ENSURE_CMD
export SWIFTCHECK_EXTRA_BIN
export SWIFTCHECK_EXTRA_BUILD_REPO
export SWIFTCHECK_EXTRA_BUILD_PRODUCT
export SWIFTCHECK_EXTRA_FLAGS
export SWIFTCHECK_EXTRA_TARGETS
export SWIFTCHECK_EXTRA_BASELINE
export SWIFTCHECK_EXTRA_DEFAULT_EXCLUDE_PATHS
export SWIFTCHECK_EXTRA_EXCLUDE_PATHS
export SWIFT_MK_CONSUMER_ROOTS
export SWIFT_MK_CONSUMER_MANIFEST
export SWIFT_MK_UPDATE_INCLUDE_DIRTY
export SWIFT_MK_UPDATE_VALIDATE
export SWIFT_MK_UPDATE_DRY_RUN

# clean restricts deletion of SWIFT_MK_DERIVED_DATA to paths below the
# checkout root. abspath collapses .. without resolving symlinks.
# clean uses pwd -P to resolve the checkout root and target parent before
# comparing paths. A parent symlink outside the checkout fails the
# containment check. clean refuses existing non-directory targets selected
# by the override, including $(CURDIR)/Package.swift.
.PHONY: clean
clean:
	@if [ -f Package.swift ]; then swift package clean >/dev/null 2>&1 || true; fi; \
		rm -rf .build; \
		rm -rf .make/.build; \
		root=$$(cd "$(CURDIR)" 2>/dev/null && pwd -P) || root="$(CURDIR)"; \
		dd="$(SWIFT_MK_DERIVED_DATA)"; \
		parent=$$(cd "$$(dirname "$$dd")" 2>/dev/null && pwd -P); \
		if [ -n "$$parent" ]; then dd="$$parent/$$(basename "$$dd")"; fi; \
		if [ -e "$$dd" ] && [ ! -d "$$dd" ]; then \
			printf 'swift-mk: refusing to remove SWIFT_MK_DERIVED_DATA=%s (not a directory)\n' "$(SWIFT_MK_DERIVED_DATA)" >&2; \
		else \
			case "$$dd" in \
				"$$root"/?*) rm -rf "$$dd" ;; \
				*) printf 'swift-mk: refusing to remove SWIFT_MK_DERIVED_DATA=%s (resolves outside the checkout)\n' "$(SWIFT_MK_DERIVED_DATA)" >&2 ;; \
			esac; \
		fi

swift-mk-bin:
	@if [ -x "$(SWIFT_MK_BIN)" ]; then "$(SWIFT_MK_BIN)" trace begin 2>/dev/null || true; fi
	@SWIFT_MK_ROOT="$(CURDIR)" bash "$(SWIFT_MK_HELPER_DIR)/swift-mk-build.sh" resolve

# The build freshness stamp lists SWIFT_MK_BIN as a normal prerequisite.
# Without this file rule, make build and make app fail in a fresh worktree
# with "No rule to make target .make/swift-mk" before swift-mk-bin can run.
# The file rule builds a missing binary by delegating to swift-mk-bin as
# an order-only prerequisite. The file rule has no recipe of its own.
# An existing binary has no normal prerequisites and is already up to date.
# make still runs swift-mk-bin to check binary freshness when the file exists.
# Under make -j, the file rule and freshness stamp cannot run the unlocked
# resolver concurrently because make runs their shared prerequisite once.
$(call swift_mk_path,$(SWIFT_MK_BIN)): | swift-mk-bin

# xcode-file-header renders Xcode file-header macros from the current git
# identity for newly created files. The renderer rewrites the plist only when
# its content changes. Consumers can invoke the target on demand.
# swift-makefile's own Makefile invokes the target on every build.
xcode-file-header: swift-mk-bin
	@"$(SWIFT_MK_BIN)" xcode-file-header \
		--templates-dir "$(SWIFT_MK_SELF_DIR)/templates/xcode" \
		--output-dir "$(XCODE_TEMPLATE_DIR)"

swift-mk-notice: swift-mk-bin
	@"$(SWIFT_MK_BIN)" notice || true

lint: lint-tools | swift-mk-notice
	@"$(SWIFT_MK_BIN)" lint

lint-tools: swift-mk-bin
	@"$(SWIFT_MK_BIN)" lint-tools

quality-guard: swift-mk-bin
	@"$(SWIFT_MK_BIN)" quality-guard

lint-swiftlint: lint-tools
	@"$(SWIFT_MK_BIN)" lint-swiftlint

lint-format: swift-mk-bin
	@"$(SWIFT_MK_BIN)" lint-format

lint-complexity: swift-mk-bin
	@"$(SWIFT_MK_BIN)" lint-complexity

lint-complexity-baseline: swift-mk-bin
	@BASELINE_UPDATE_MODE=sync "$(SWIFT_MK_BIN)" baseline complexity

lint-complexity-baseline-prune-fixed: swift-mk-bin
	@BASELINE_UPDATE_MODE=prune-fixed "$(SWIFT_MK_BIN)" baseline complexity

lint-complexity-baseline-remove-fixed: lint-complexity-baseline-prune-fixed

lint-complexity-baseline-accept-new: swift-mk-bin
	@BASELINE_UPDATE_MODE=accept-new "$(SWIFT_MK_BIN)" baseline complexity

lint-files: lint-tools swiftcheck-extra-bin
	@"$(SWIFT_MK_BIN)" lint-files

lint-diff: lint-tools swiftcheck-extra-bin
	@"$(SWIFT_MK_BIN)" lint-diff

fmt: lint-tools
	@"$(SWIFT_MK_BIN)" fmt

test: swift-mk-bin
	@"$(SWIFT_MK_BIN)" test

log-audit: swift-mk-bin
	@"$(SWIFT_MK_BIN)" log-audit

audit: swift-mk-bin
	@"$(SWIFT_MK_BIN)" audit

analyze: lint-deadcode
	@if [ -n "$(strip $(SWIFT_ANALYZE_CMD))" ]; then eval "$(SWIFT_ANALYZE_CMD)"; fi

lint-deadcode: swift-mk-bin
	@"$(SWIFT_MK_BIN)" lint-deadcode

swiftcheck-extra-bin: swift-mk-bin
	@"$(SWIFT_MK_BIN)" swiftcheck-extra-bin

swiftcheck-extra: swiftcheck-extra-bin
	@"$(SWIFT_MK_BIN)" swiftcheck-extra

lint-swiftlint-baseline: swift-mk-bin
	@BASELINE_UPDATE_MODE=sync "$(SWIFT_MK_BIN)" baseline swiftlint

lint-swiftlint-baseline-prune-fixed: swift-mk-bin
	@BASELINE_UPDATE_MODE=prune-fixed "$(SWIFT_MK_BIN)" baseline swiftlint

lint-swiftlint-baseline-remove-fixed: lint-swiftlint-baseline-prune-fixed

lint-swiftlint-baseline-accept-new: swift-mk-bin
	@BASELINE_UPDATE_MODE=accept-new "$(SWIFT_MK_BIN)" baseline swiftlint

lint-swiftlint-scope: lint-tools
	@"$(SWIFT_MK_BIN)" lint-swiftlint-scope

lint-swiftlint-baseline-scope: swift-mk-bin
	@BASELINE_UPDATE_MODE=sync "$(SWIFT_MK_BIN)" baseline swiftlint-scope

lint-swiftlint-baseline-scope-accept-new: swift-mk-bin
	@BASELINE_UPDATE_MODE=accept-new "$(SWIFT_MK_BIN)" baseline swiftlint-scope

lint-deadcode-baseline: swift-mk-bin
	@BASELINE_UPDATE_MODE=sync "$(SWIFT_MK_BIN)" baseline deadcode

lint-deadcode-baseline-prune-fixed: swift-mk-bin
	@BASELINE_UPDATE_MODE=prune-fixed "$(SWIFT_MK_BIN)" baseline deadcode

lint-deadcode-baseline-remove-fixed: lint-deadcode-baseline-prune-fixed

lint-deadcode-baseline-accept-new: swift-mk-bin
	@BASELINE_UPDATE_MODE=accept-new "$(SWIFT_MK_BIN)" baseline deadcode

swiftcheck-extra-baseline: swift-mk-bin
	@BASELINE_UPDATE_MODE=sync "$(SWIFT_MK_BIN)" baseline swiftcheck-extra

swiftcheck-extra-baseline-prune-fixed: swift-mk-bin
	@BASELINE_UPDATE_MODE=prune-fixed "$(SWIFT_MK_BIN)" baseline swiftcheck-extra

swiftcheck-extra-baseline-remove-fixed: swiftcheck-extra-baseline-prune-fixed

swiftcheck-extra-baseline-accept-new: swift-mk-bin
	@BASELINE_UPDATE_MODE=accept-new "$(SWIFT_MK_BIN)" baseline swiftcheck-extra

build-check: swift-mk-bin
	@"$(SWIFT_MK_BIN)" build-check

check: lint

baseline: swift-mk-bin
	@BASELINE_UPDATE_MODE=sync "$(SWIFT_MK_BIN)" baseline all

baseline-prune-fixed: swift-mk-bin
	@BASELINE_UPDATE_MODE=prune-fixed "$(SWIFT_MK_BIN)" baseline all

baseline-remove-fixed: baseline-prune-fixed

baseline-accept-new: swift-mk-bin
	@BASELINE_UPDATE_MODE=accept-new "$(SWIFT_MK_BIN)" baseline all

baseline-add-new: baseline-accept-new

update-go-mk:
	@printf 'swift-makefile: use update-swift-mk instead of update-go-mk\n'
	@exit 2

update-swift-mk swift-mk-sync:
	@SWIFT_MK="$(SWIFT_MK)" bash "$(SWIFT_MK_HELPER_DIR)/swift-mk-sync.sh" update

smoke-fetch:
	@bash "$(SWIFT_MK_HELPER_DIR)/swift-mk-sync.sh" smoke-fetch

update-consumers:
	@bash "$(SWIFT_MK_HELPER_DIR)/swift-mk-fleet-update.sh" update

update-consumers-dry-run:
	@SWIFT_MK_UPDATE_DRY_RUN=1 bash "$(SWIFT_MK_HELPER_DIR)/swift-mk-fleet-update.sh" dry-run

install-hooks:
	@bash "$(SWIFT_MK_HELPER_DIR)/install-hooks.sh"

$(foreach m,$(SWIFT_MK_MODULES),$(eval -include .make/$(m)))

endif
