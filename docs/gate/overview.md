# Build gate

Local `make build` runs lint before it invokes the configured build command. Each compiler step can run for as long as the build needs. Direct `swift-mk toolchain` commands do not run lint.

[GatedBuild](../../Sources/SwiftMkCore/GatedBuild.swift) runs the required checks before it calls the compile closure. [HardGateTests](../../Tests/SwiftMkCoreTests/HardGateTests.swift) verifies that a failed check prevents compilation.

## Build chokepoints

Every build the engine drives goes through one of two chokepoints, which share the build lock and cache settings. [`Toolchain`](../../Sources/SwiftMkCore/Toolchain.swift) drives xcodebuild, and [`SwiftPM`](../../Sources/SwiftMkCore/SwiftPM.swift) drives the `swift` command-line tool as a subprocess. The engine does not link the swift-package-manager library. [NoLibSwiftPMImportTests](../../Tests/SwiftMkCoreTests/NoLibSwiftPMImportTests.swift) enforces that. See [build](../build/overview.md) for the routing contract and the cache flags.

## No direct toolchain in consumer files

[`BuildToolingAudit`](../../Sources/SwiftMkCore/BuildToolingAudit.swift) fails the gate when a consumer Makefile invokes `tuist`, `xcodegen`, `xcodebuild`, or `codesign` directly instead of routing through `$(SWIFT_MK_BIN) toolchain`. There is no opt-out marker.

## Serialized per worktree

[`BuildLock`](../../Sources/SwiftMkCore/BuildLock.swift) serializes every build the engine drives in one worktree behind one re-entrant `flock`, while builds in separate worktrees stay parallel. See the [dead-code gate](../deadcode/overview.md) for why a partial index must never be scanned.
