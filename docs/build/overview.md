# How Swift projects build

A project defines its own build steps in its [Makefile](../../Sources/SwiftMkCore/Resources/scaffold/Makefile.tmpl). The [bootstrap rules](../../bootstrap.mk) prepare the engine and include its shared recipes. Make decides [when to rebuild](freshness.md). When a build runs, `swift-mk` checks the project settings, prepares the project, runs the required checks and invokes the project command.

## How the engine selects commands

The engine uses an explicit project command when the project supplies one. Empty values and values that contain only whitespace use the defaults.

| Setting | Purpose |
| --- | --- |
| `SWIFT_GENERATE_CMD` | Prepare generated sources or an Xcode project. |
| `SWIFT_BUILD_CMD` | Compile the product. A developer tool can run several compile steps in this command. |
| `SWIFT_TEST_CMD` | Run the project's tests. |
| `SWIFT_RUN_CMD` | Launch the product after a successful build. |
| `SWIFT_DEPLOY_CMD` | Deploy the product after a successful build. Both `make deploy` and `make install` use this command. |
| `SWIFT_CLEAN_CMD` | Remove project outputs after the engine cleans shared build directories. |

SwiftPM projects use the engine's Swift package build and test commands by default. For Xcode projects, the scheme and generator determine the default commands. Tuist builds a workspace. XcodeGen creates a project that Xcode builds directly. A committed Xcode project uses the direct build without generation.

The engine invokes the command-line tools as child processes. It uses the [compiler cache settings](../caching/overview.md) and the [worktree build lock](lock.md) across project commands. The [tooling rules](enforcement.md) cover direct tool invocations and shared recipe conflicts.

## What runs before compilation

The project declares its required values in `SWIFT_MK_REQUIRED_SETTINGS`. The engine checks those values before generating the project, compiling, testing, deploying or building release artifacts. A missing value stops the command and identifies the setting and the command to retry.

The build prepares the [signing configuration](../signing/overview.md) after generation. The [build gate](../gate/overview.md) must succeed before the project command can start. A failed project command stops product signing and signature checks.

## How verification differs from an ordinary build

`make verify` runs the verification build, tests and quality checks in order. Each stage stops the sequence on failure. The verification build can compile test targets along with the product. The test command can then reuse those binaries.

For example, this repository's [verification commands](../../Makefile) compile release tests with `--build-tests` and run them with `--skip-build`. A standalone `make verify-test` with that configuration needs the output of the verification build. The [CI workflow](../ci/overview.md) runs all three stages in one checkout.
