# Compilation caching

The compiler stores each result under a key that depends on its inputs. When the compiler finds a matching key and all the output files, it can reuse the result. This storage model is called a content-addressed store (CAS).

## Xcode and SwiftPM

The [build commands](../build/overview.md) enable the Xcode compilation cache by default on Xcode 26 and later. Xcode can map different checkout paths to a common prefix so two worktrees can reuse a result.

SwiftPM uses explicit modules for compilation caching. The engine checks the compiler for support and checks the Swift version when the compiler omits the flag from its help text. Swift 6.3 and later support the flag. SwiftPM includes build paths in its keys, so moving a checkout can prevent reuse. GitHub-hosted runners normally use a consistent checkout path for a repository.

Both compilers keep their stores outside DerivedData. Clearing DerivedData for dead code analysis preserves those results. The engine uses separate directories under `SWIFT_MK_CACHE_ROOT`, which defaults to `~/Library/Caches/swift-mk`.

| Compiler | Directory setting | Example |
| --- | --- | --- |
| Xcode | `SWIFT_MK_XCODE_CACHE_PATH` | LMD builds its Metal shader library. |
| SwiftPM | `SWIFT_MK_SWIFTPM_CACHE_PATH` | LMD builds its Swift products. |

For C and C++ builds, the engine selects `ccache` first and then `sccache` from the executable search path. The setting `SWIFT_MK_BUILD_CACHE` selects a specific tool or disables the wrapper with `off`. Xcode uses a separate compiler launcher. SwiftPM receives the wrapper in its compiler commands.

## Compiler statistics

The engine counts compiler hits and misses for each invocation. The hit rate excludes jobs that the build system skipped. Xcode can miss locally and still replay the result from the remote cache. Only the final replay decision counts. The wrapper prints its own cumulative statistics after the project command.

| Setting | Effect |
| --- | --- |
| `SWIFT_MK_XCODE_CACHE_DIAGNOSTICS=true` | Print individual Xcode cache remarks. |
| `SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS=true` | Print individual SwiftPM cache remarks. |

## Remote cache

On a Mac, the engine uses the Git origin to request a separate proxy socket for each repository. GitHub Actions supplies the repository and runner. The shared workflows use `CAS_AUTH_TOKEN` for cache requests and use the capacity credential when the cache secret is absent. Fork pull requests skip the proxy.

The local proxy matches compiler keys to remote lookups and reports totals to the broker. Only the proxy receives individual keys from the engine. Overlapping builds on a socket can make the source of a hit ambiguous. Older proxies can serve compilation requests without accepting reports.

A compiler hit alone does not identify the source. The broker counts action lookups and output downloads separately. A remote lookup can succeed even when the compiler has to rebuild a missing output.

## GitHub Actions caches

The [cache plan](../../Sources/SwiftMkCore/CachePlan.swift) separates files by how often they change and which jobs write them.

| Cache | Contents | Reuse |
| --- | --- | --- |
| Dependencies | Package checkouts, module caches, compiler wrappers' caches and mise tools | Jobs with matching dependencies can share these files. |
| Build | SwiftPM intermediates and the DerivedData build database | The key includes the build configuration and commit. |
| Compilation | Xcode and SwiftPM stores | Each compiling job saves a separate entry for its run attempt. |

GitHub accepts only the first save for a cache key. Each compiling job restores its latest entry first, then tries entries from other jobs with matching dependencies. A weekly key limits the restore history. GitHub allows a pull request to restore entries from its branch, its base branch and the default branch. Builds on the default branch can therefore provide initial results for new pull requests.

When the hosted runner connects to the remote store, it skips the build and compilation archives. It still restores dependencies.

## Self-hosted runners

The pool shares a checkout directory for immutable package sources. When the directory contains checkouts, Xcode skips automatic package resolution. The writable package support and module caches use local storage on each virtual machine. Each runner slot has a separate Tuist dependency cache so concurrent jobs cannot overwrite each other's downloads.
