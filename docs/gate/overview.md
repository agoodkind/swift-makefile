# What stops a build

When Make needs to rebuild, `swift-mk make build` runs the project's compile command only after the required checks pass. A project with a separate build target can use `swift-mk build --command` to apply the checks to its own command. A lint failure stops the build before the compiler can produce a new product.

## Which checks run

The build checks project requirements, generates the project and prepares signing. It then checks [build tool invocations](../build/enforcement.md), source quality, target membership and [unused code](../deadcode/overview.md). It also audits dependencies and runs the project's log audit when the project supplies one.

Only a valid GitHub identity token for the current repository and workflow run lets a build defer lint to the [CI quality stage](../ci/overview.md). A missing token or a failed verification leaves the build checks active.

## How paths select lint rules

Git supplies tracked and untracked Swift files under the working directory. The engine omits ignored untracked files and declared generated outputs. Each tool applies its own exclusion patterns.

The engine treats a file as a test when its filename ends in `Tests.swift` or a parent directory name ends in `Tests`. The formatter checks both groups. SwiftLint applies the full project rules to app code and a smaller set to tests. Test files keep the test-specific and custom rules, plus the header check outside GitHub Actions. The engine reports complexity separately from other app findings. It omits test files from complexity, custom SwiftSyntax analysis and unused-code findings.

A path can misrepresent what a target actually builds. For example, a Swift file under a directory named `WidgetTests` would receive test rules even if the app compiled it. The membership check rejects that mismatch. It also rejects an app path that only test targets compile and app code outside every target. The check reads Xcode projects and Swift package descriptions without compiling the product.

## Which commands can check sources alone

`make lint` and `make check` inspect sources without requiring signing credentials or generating a project. They can also inspect an existing Xcode project or a root Swift package without a generation command. The commit hook checks staged changes without requiring a generated project.

A full build rejects file and line filters. `make lint-files` checks selected files, and `make lint-diff` checks staged changes. Neither command authorizes a later build.

`make test` checks required settings and prepares the project before testing. Tests can compile code without running the build's lint checks. Direct toolchain commands also do not run lint.
