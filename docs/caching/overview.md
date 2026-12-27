# Caching

The cache subsystem speeds builds across runs and across worktrees, and the engine owns it, so a consumer hand-rolls no caching. The goal is build speed and macOS CI cost, not a cheap skip.

## Local toolchain and lint checks

Make caches compiler capabilities under `SWIFT_MK_CACHE_ROOT`. A change to the selected toolchain or its executables triggers new probes. Help and standalone formatting skip these probes.

On macOS, the analyzer reuses findings for files with matching paths and contents when the binary and enabled rules also match. Each checkout stores its own results. CI scans every file. The engine still applies exclusions and compares findings with current baselines on every scan.

When both SwiftLint checks run together with the shared configuration and default complexity rules, the engine filters the full results for the complexity check. Each check retains its own baseline. Custom rules or flags can require a second scan.

## Linux engine setup

GitHub Actions restores the Linux engine binary by source and runtime. If the binary cache misses, the action requests the matching published binary. Only a missing release asset triggers a source build. That build restores SwiftPM build files from a separate cache for the matching architecture and runtime.

## Engine-owned cache plan

[`CachePlan`](../../Sources/SwiftMkCore/CachePlan.swift), [`CachePaths`](../../Sources/SwiftMkCore/CachePaths.swift), and [`CacheService`](../../Sources/SwiftMkCore/CacheService.swift) compute the cache plan, resolve the cache paths, and run the cache operations. [`BuildCache`](../../Sources/SwiftMkCore/BuildCache.swift) auto-detects ccache and compiles through it. The deleted `cache-plan.sh` does not return; the logic is Swift.

## Three cache buckets

[`CachePaths`](../../Sources/SwiftMkCore/CachePaths.swift) sorts the cacheable directories into three buckets, because they have different lifetimes and writers:

- The dependency bucket holds job-invariant downloads: SPM checkouts, the module cache, and mise installs. Every gate fetches the same ones, so one shared key is correct. Pool runners keep only SPM checkouts on the shared host mount, because package-support state and module caches are write-heavy.
- The build bucket holds commit-keyed intermediates: the `.build` dirs and the DerivedData build database.
- The compile bucket holds the compilation cache (CAS) stores. These are build products, not downloads, and only the compiling gates fill them, so they get their own bucket and their own keying.

## Compile-cache stores live outside DerivedData

The compilation cache stores sit under `~/Library/Caches/swift-mk`, outside DerivedData, so the dead-code coverage build's `rm -rf` of DerivedData cannot destroy them. The [build](../build/overview.md) chokepoints apply the compile-cache flags, and the cache plan and paths are in [caching](../caching.md).

## The compile bucket rolls per writer

GitHub `actions/cache` keeps only the first save under a key, and the compiling gates fill the compile cache by different amounts, so a single shared key would let whichever gate finishes first fix the contents. [`CachePlan`](../../Sources/SwiftMkCore/CachePlan.swift) keys the compile bucket as a rolling cache instead: the key carries the writing gate and a value unique to the run attempt, so every save lands under a fresh name and the pile accumulates across runs and re-runs. Restore-keys prefer the gate's own latest pile, then any sibling gate's pile for the same dependencies. Only a compiling gate (`verify`, `build`, `test`, `lint-deadcode`, `deadcode`, `swiftcheck-extra`, `release-build`) restores and saves the compile bucket; the sibling fallback is what lets the release build replay the pile Verify saved for the same dependencies. The key also carries the weekly epoch, so the rolling history is capped: the pile rolls forward within a week, and each new week starts a fresh family so old piles age out under GitHub's expiry rather than one entry per run accumulating against the cache quota. Locally there is no such constraint, because every worktree appends to one live content-addressed folder; the rolling key is how that same pile is carried across separate CI machines, which have no shared folder.

## Cross-runner reuse

The compile bucket is content-addressed and restored by architecture-stable keys, so a pile built on one runner replays on another, pool or hosted. When a hosted runner connects to the remote CAS, it does not restore or save the build and compile buckets. The SwiftPM compile cache is on by default, the SwiftPM peer of the Xcode cache, enabled by the engine on any toolchain that supports the flag (Swift 6.3+) and routed through the [`SwiftPM`](../../Sources/SwiftMkCore/SwiftPM.swift) chokepoint; a consumer sets nothing and the engine owns it with no opt-out.

## Pool cache contract

Pool runners share the SPM checkout directory with `-clonedSourcePackagesDirPath`, and populated checkouts also receive `-disableAutomaticPackageResolution` so the build reads those checkouts without resolving new versions. The writable package-support cache moves to `-packageCachePath` under `SWIFT_MK_POOL_LOCAL_CACHE`, and `MODULE_CACHE_DIR` also moves under that VM-local root.

The bootstrap SwiftPM build can share repository downloads with `--cache-path`, but it passes `--manifest-cache none` so SwiftPM does not open its shared manifest-cache database on the pool mount.

## The default branch warms the cache for pull requests

GitHub scopes each cache to the branch that wrote it. A build on a pull request restores caches from its own branch, from its base branch, and from the repository default branch, and nothing from an unrelated branch. A pull request that targets the default branch therefore restores a warm compile cache only when the default branch already holds one.

The default branch holds a compile cache after a build runs on it. A consumer that builds on the default branch gives every later pull request a warm pile to restore. A consumer whose CI runs only on pull requests never fills the default branch, so each first pull-request build compiles cold. The consumer trigger for this is in [ci](../ci/overview.md).
