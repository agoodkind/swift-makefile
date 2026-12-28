# How the engine checks project recipes

A project can add targets and prerequisites to its [Makefile](../../Sources/SwiftMkCore/Resources/scaffold/Makefile.tmpl). Replacing a shared recipe would let that project run a different command under a shared name.

## Shared recipes

During parsing, `swift-mk validate-make` asks Make to read the consumer's rules again. The second parse stops before Make executes a target. The engine checks Make's duplicate recipe warnings for a conflict between a shared recipe and a project recipe.

For example, if a project defines its own `build` recipe before or after the shared include, the initial parse fails even for `make help`. The diagnostic identifies the project file, line and target. The project can give those steps a distinct target name and select that target through `SWIFT_BUILD_CMD`. A prerequisite without a recipe does not replace the shared command.

## Direct tool invocations

The [build tooling audit](../../Sources/SwiftMkCore/BuildToolingAudit.swift) checks recipe commands in the entry Makefile. It rejects direct calls to the Xcode toolchain and project generators. It also flags the Swift package commands that build, test or run code. A project can still declare a build command in a variable. The engine evaluates that command after the [build gate](../gate/overview.md) succeeds.

The signing audit also checks project manifests and project scripts for direct `codesign` calls. The engine provides `swift-mk codesign-run` for signing work that the project controls.

## Swift developer tools

The `unrouted_build_tooling` rule checks Swift syntax for literal build tool names in function arguments and argument arrays. For example, the analyzer flags a developer tool when it launches `swift` with `build` as the subcommand. It permits package metadata queries and standalone Swift scripts.

Static analysis cannot infer every command that a program constructs at runtime. A developer tool can call `swift-mk toolchain` to use the engine's compiler options and worktree lock. The outer build command remains responsible for lint.
