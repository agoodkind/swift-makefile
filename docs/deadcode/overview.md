# How the dead code check works

Periphery uses the Swift compiler's index to find unused declarations. If the compiler misses a source file, the index can omit a real reference. The engine checks coverage before it accepts findings or reports success.

The [build gate](../gate/overview.md) runs this check before the project command. Source lint and the CI quality stage do not build a separate index.

## Package and Xcode scans

A Swift package uses Periphery's package scan. The engine supplies the compilation cache flags that the product build uses. Both builds can then reuse SwiftPM modules without mixing incompatible compiler modes.

When a build declares an Xcode workspace, project or scheme, the engine also prepares an Xcode index. An Xcode project without a package manifest needs only the Xcode scan. A project with both kinds of targets can pass its package scan and fail its Xcode scan. The output identifies the scan that produced each result.

## How the engine chooses schemes and platforms

The engine reads the project's shared schemes and checks which ones Xcode can build in the selected project or workspace. It selects schemes that build eligible targets for testing. It excludes test bundles, command-line tools and targets that the package scan covers. If the project lacks shared schemes, the engine checks Xcode's automatic target schemes. An Xcode scan fails if the engine cannot identify an eligible scheme.

For each scheme, Xcode reports destinations after resolving the project's settings. A project file alone can omit a platform that a configuration file enables. For example, a scheme can support both Mac Catalyst and iPhone even if the project file explicitly lists only Catalyst.

The engine builds each supported destination separately and records a distinct result bundle for each. It uses the simulator for iOS. A source file can contain platform-specific branches, and an index entry for one platform cannot establish that another platform compiled its branch.

## How the engine builds a complete index

The coverage build uses one architecture and disables signing and compilation caching. A cache hit can reuse a compiled object without writing its index entries. Xcode writes intermediate files under the project's DerivedData directory. The engine resolves a relative directory against the project before invoking Xcode, which keeps package intermediates out of shared dependency checkouts.

A project can set `SWIFT_XCODE_PREBUILD_CMD` to prepare a native library before Xcode builds. The coverage build uses that step too. The [worktree lock](../build/lock.md) coordinates builds that share intermediate files.

The engine waits for index writes to settle, then compares each represented target's expected sources with the files in the index. If the index contains only part of a target, the engine stops before Periphery scans that index. A missing store or failed compilation also fails the check.

A separate coverage check catches files outside the targets that Xcode compiled. It compares the [project source list](../../Sources/SwiftMkCore/LintSourceSet.swift) with the root package's declared sources and the Xcode index. It excludes manifests, Tuist configuration and standalone interpreter scripts. It counts sources under nested package roots as the responsibility of those packages. A failure lists uncovered paths and reports where it saved the full list when available.

## How the engine evaluates findings

A method can implement a protocol requirement without any caller referring to the concrete method by name. The engine checks whether the index links that implementation to a requirement that other code references. It drops the unused-code finding only when the index supplies that evidence. A requirement without a caller does not exempt the implementation.

The engine excludes test files and declared generated outputs from unused-code findings. New findings outside the project's baseline fail the check.
