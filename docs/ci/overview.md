# Continuous integration and releases

Each consumer chooses which events start [the reusable CI workflow](../../.github/workflows/_ci.yml). The caller that `swift-mk scaffold` creates runs CI for pull requests against `main`. It leaves publication to [the release workflow](../../.github/workflows/_release.yml). A consumer that also runs CI on pushes to the default branch can populate that branch's compiler cache.

Consumer jobs install the latest released `swift-mk`. The engine's own jobs build the binary from source. A workflow change that needs a new engine command depends on a release that includes the command.

## How CI selects work

Linux jobs run `swift-mk ci` directly on Ubuntu. Only the engine repository uses the Swift image to build the Linux binaries. Index store analysis requires macOS. Before requesting a macOS runner, Verify requires successful change detection and a successful check of earlier pull requests.

By default, a pull request against another branch in a stack waits for the workflow on the latest commit of its base branch. Each pull request waits for the one directly below it. A failed or timed out wait blocks Verify. The job allows up to 350 minutes. The caller can disable the wait with `wait-for-downstack: false`.

The change detector compares the head commit with the merge base for a pull request or feature branch. On a push to the default branch, it compares the head with the commit before the push. It works from the repository root even when the project occupies a subdirectory.

The detector reads the current Swift package or committed Xcode project to find source files, test targets and resources. It checks the files that Git selects for lint separately. The following changes can require CI.

- A change to a source file, resource or directory in `extra-dirs` can require a build. This includes documentation that a project embeds in its output.
- A change to a file that lint checks or to the lint configuration requires lint.
- Changes to project settings, workflows, actions and baselines require both checks. The detector keeps the classification of a deleted configuration file.
- For a project that requires generation, the detector treats every change outside documentation as relevant. It also runs both checks for deletions outside documentation when the head commit can no longer establish membership.

Either kind of change runs Verify. When the detector cannot establish the comparison or read the build graph, it requests a full run. A documentation change outside the project inputs normally skips the macOS work. The Linux jobs still report the required checks. Setting `skip-unchanged: false` requests a run even when the detector finds the change irrelevant.

## How Verify builds and tests

The pool attempt and the hosted retry both call [the verification workflow](../../.github/workflows/_verify.yml). Each attempt runs on one macOS runner. The parent workflow reports the result as `CI / swift / Verify`.

The command `swift-mk ci run-verify` runs the optional `setup-target` first. For example, Cell Tunnel uses the App Store Connect credentials in this step to create provisioning profiles. The engine omits those credentials from the build, test and quality commands.

For ordinary builds, the command runs `make verify`. For a release dry run, the workflow reports each stage separately.

1. The Quality stage runs `make verify-quality` first after generating the project when needed. It checks formatting, SwiftLint rules, complexity, target membership and the custom Swift checks. It audits dependencies without requiring local signing settings. The separate dead code check needs its own compilation and index.
2. The Build stage runs `make verify-build`. A build can skip its own lint pass only when the engine verifies a token from GitHub. The engine checks the signature, issuer, audience and validity period. The repository and run ID must also match. If GitHub cannot issue the token or verification fails, the build runs lint before compiling.
3. The Tests stage runs `make verify-test`. A project can set `SWIFT_VERIFY_BUILD_CMD` to compile its tests along with the product. A matching `SWIFT_VERIFY_TEST_CMD` can then execute the tests without rebuilding. Each stage uses the project's normal command when the project omits its override.
4. The Release stage runs when the caller enables `release-dry-run` and the run can use the signing secrets. It builds the release artifacts on the runner that just compiled the project. The release settings control notarization and stapling. This verification stage never publishes a release.

The caller grants `id-token: write` for GitHub identity verification. With release dry runs enabled, the workflow publishes a commit status for each stage on the pull request head. This requires `statuses: write`. A reporting failure, such as a read-only token on a fork, does not change the stage result.

A failed stage reports `failure`. The workflow reports unfinished stages after a failure or cancellation as `error`. An intentional skip reports `success`. When CI skips macOS work for a release dry run, Linux reports all four statuses.

Fork and Dependabot pull requests skip certificate import and the signed dry run in this mode. They still run the first three stages when the change requires verification. Signed runs use `release-timeout-minutes`. Other runs use `timeout-minutes`.

## How CI chooses a runner

`swift-mk ci plan-runner` checks the pool broker for available runners. The broker can select the self-hosted pool when it has capacity. A fork, an empty capacity URL, a failed request or an unusable response selects the GitHub-hosted runner.

Setting `force-hosted: true` or adding the `ci-force-hosted` pull request label selects GitHub hosting even if the pull request also has `ci-force-pool`. The pool label can force a self-hosted run only when the fork guard and capacity URL allow it.

If the self-hosted attempt fails from runner or environment errors while the workflow is still active, a separate job retries on GitHub. Deterministic failures in Quality, Build, Tests, or Release stop immediately without retrying on GitHub. The aggregate check accepts success from either attempt. A whole-run cancellation stops the retry. A newer push can cancel an older run for that ref.

A queue watcher cancels the entire run when a pool job waits past its limit. The scheduled pool watchdog also checks for stranded jobs. Neither cancellation starts a new run automatically. A new push starts a fresh capacity check.

## How the runner handles credentials

The build environment scopes GitHub credentials to the job. It disables the Git credential helper for GitHub and fails if a stale access token remains in the macOS keychain. SwiftPM can otherwise wait for a keychain prompt while fetching an artifact.

Before importing a signing certificate, the engine reads the user's keychain search list. The workflow runs `swift-mk ci signing-cleanup` after the build, even if a step fails. Cleanup deletes the temporary signing keychain and restores the search list.

## How release jobs publish

The release workflow defaults to manual publication. A caller can set `release-on-merge` to `prerelease` or `stable` to publish on a push to `main`. Manual dispatch selects the release track. Every release builds the commit that triggered the workflow. A stable release uses the UTC date for its tag. If a Git tag or release already uses that date, the engine adds the first available revision suffix, starting with `-r1`.

The command `swift-mk ci resolve-release-source` selects the track and commit before the macOS build. The engine release also builds a Linux archive from that commit. The macOS job runs `swift-mk ci release-build` to build the distribution and compute checksums after notarization and stapling. The publish job verifies the checksums before creating the GitHub release.

A separate macOS job can run `swift-mk ci verify-release` to check the published asset's signature and version. The input `post-publish-timeout-minutes` limits this job independently.
