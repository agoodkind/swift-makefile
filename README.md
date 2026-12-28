# swift-makefile

Use `swift-mk` to build Swift packages and Xcode projects with shared lint, compiler caching, signing and CI rules. Each project keeps its product commands in its own Makefile. Run `make help` from the project directory to list the shared commands.

## Set up a project

Use an Apple silicon Mac with Xcode, Git, Bash and GNU Make. Install Tuist or XcodeGen if the project uses it. The Linux release supports CI tasks such as change detection and release metadata.

1. Open the project directory in a Git checkout. For a repository with several projects, select the directory that contains the Swift package or Xcode project.
2. Run the [scaffold installer](scaffold.sh) to preview the files the engine would write.

   ```sh
   curl -fsSL https://raw.githubusercontent.com/agoodkind/swift-makefile/main/scaffold.sh | bash -s -- --dry-run
   ```

3. Repeat the command without `--dry-run`. The engine creates the [project Makefile](Sources/SwiftMkCore/Resources/scaffold/Makefile.tmpl) and [bootstrap rules](bootstrap.mk). It writes workflow callers at the Git root and project settings in the selected directory.
4. Declare required settings in `SWIFT_MK_REQUIRED_SETTINGS`. Set shared values in the shell environment. Keep product identifiers and project commands in the repository. See [signing](docs/signing/overview.md) for local overrides and identity selection.
5. Run `make build`, then `make test`. Review the generated files before committing them.

A later scaffold run repairs the bootstrap rules, workflow permissions, ignore patterns and marked instructions. It warns before keeping a customized Makefile. Run `swift-mk scaffold --directory safari --dry-run` to preview changes for a nested project.

## Build and check changes

| Command | Behavior |
| --- | --- |
| `make build` | Check required settings, generate the project, run the build checks and compile when the inputs change. |
| `make build FORCE=1` | Repeat the build even when the stamp is current. |
| `make check` or `make lint` | Check the source tree without requiring local signing credentials. |
| `make fmt` | Format app and test sources. |
| `make lint-diff` | Check staged changes. |
| `make lint-files LINT_FILES="Sources/App.swift"` | Check selected files. |
| `make lint-targets` | Check that Swift paths agree with build targets. |
| `make lint-deadcode` | Build an index and check for unused declarations. |
| `make test` | Prepare the project and run tests. |
| `make verify` | Run the verification build, tests and quality stage in order. |
| `make install-hooks` | Install the staged lint check in the repository's Git hook directory. |

The [build commands](docs/build/overview.md) support custom product steps. The [stamp rules](docs/build/freshness.md) explain when Make skips a build. The [build gate](docs/gate/overview.md) explains how Git selects files and which rules apply to tests.

Declare generated files with `SWIFT_MK_GENERATE_OUTPUTS`. Each check accepts its own comma-separated path patterns.

| Check | Setting |
| --- | --- |
| SwiftLint and complexity | `SWIFTLINT_EXCLUDE_PATHS` |
| Swift formatting | `SWIFT_FORMAT_EXCLUDE_PATHS` |
| Target membership | `LINT_TARGETS_EXCLUDE_PATHS` |
| [Dead code](docs/deadcode/overview.md) | `PERIPHERY_EXCLUDE_PATHS` |
| SwiftSyntax rules | `SWIFTCHECK_EXTRA_EXCLUDE_PATHS` |

For example, `unrouted_build_tooling:Sources/Toolchain\.swift` excludes one rule for the matching file. Other rules still check that file.

## Maintain lint baselines

SwiftLint, complexity, Periphery and the custom analyzer compare findings against separate JSON Lines baselines. A baseline update requires `BASELINE_CONFIRM=1` and a valid `BASELINE_TOKEN`. Keep the token out of logs.

- Run `make baseline-prune-fixed` to remove findings that no longer occur.
- Run `make baseline-accept-new` to accept new findings after review.
- Run `make lint-swiftlint-scope RULE=<rule_id>` to inspect one rule. Use `make lint-swiftlint-baseline-scope` with the rule to update only that scope.

## Maintain the engine

The [installer](docs/fetch/overview.md) selects a released binary and verifies it before installation. Run `make smoke-fetch` to check a fresh download without replacing the working copy. Run `make update-swift-mk` to refresh the installation.

For engine development, set `SWIFT_MK_DEV_DIR` to the absolute path of a local swift-makefile checkout. The engine repository selects its own checkout. Run `make check`, `make build` and `make test` before submitting a change.

The [cache settings](docs/caching/overview.md) control compiler and dependency reuse.

## Update workflow callers

Run `swift-mk ci --help` to list the commands that the [CI and release workflows](docs/ci/overview.md) use. Both macOS runner attempts call [the shared verification workflow](.github/workflows/_verify.yml).

1. Replace the Extra Targets job with project-specific jobs in the caller. Remove the `targets` and `extra-targets` inputs.
2. Use the workflow logs to investigate failures. The `ci-diagnostics` label does not start a watcher or uploads diagnostic reports.
3. Remove `candidate-tag` and `candidate-asset-pattern` from release callers. Remove the emergency commit inputs `source-sha` and `allow-source-sha` as well. Select the branch or tag when starting the release and choose the release track.

For a runner that only needs updates and cache pruning, run [install.sh](install.sh) on an Apple silicon Mac. It installs `swift-mk-maint`. Run `swift-mk-maint update check` to check the release or `swift-mk-maint cache prune --path <directory> --max-bytes <limit>` to limit a cache.
