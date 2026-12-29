//
//  CachePathsTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-24.
//  Copyright © 2026, all rights reserved.
//

import Testing

@testable import SwiftMkCore

// MARK: - CachePathsTests

enum CachePathsTests {}

private func sampleInputs(
  spmCachePath: String? = "/h/Library/Caches/swift-mk/SourcePackages",
  moduleCachePath: String? = "/h/Library/Caches/swift-mk/ModuleCache",
  xcodeCachePath: String? = "/h/Library/Caches/swift-mk/CompilationCache",
  swiftpmCachePath: String? = nil,
  extraPaths: [String] = []
) -> CachePaths.Inputs {
  CachePaths.Inputs(
    home: "/h",
    derivedDataPath: "/ws/.derived-data",
    spmCachePath: spmCachePath,
    moduleCachePath: moduleCachePath,
    xcodeCachePath: xcodeCachePath,
    swiftpmCachePath: swiftpmCachePath,
    extraPaths: extraPaths)
}

@Test
func dependencyBucketKeepsLegacyHomeCaches() {
  let resolved = CachePaths.resolve(sampleInputs())
  // Parity with the former cache-plan.sh dependency list.
  for expected in [
    "/h/.cache/tuist",
    "/h/.local/share/mise/downloads",
    "/h/.local/share/mise/installs",
    "/h/.local/share/mise/plugins",
    "/h/Library/Caches/org.swift.swiftpm",
    "Tuist/.build",
  ] {
    #expect(resolved.dependency.contains(expected), "missing \(expected)")
  }
  for expected in [
    "/h/Library/Caches/ccache",
    "/h/Library/Caches/Mozilla.sccache",
    "/h/.cache/sccache",
  ] {
    #expect(resolved.ccache.contains(expected), "missing \(expected)")
    #expect(!resolved.dependency.contains(expected), "unexpected \(expected) in dependency")
  }
}

@Test
func dependencyBucketAddsSharedSwiftMkCaches() {
  // The shared module and SPM caches are true downloaded inputs, so they stay in the
  // job-invariant dependency bucket. The CAS store is a build product, so it lives in
  // the compile bucket (see the compile-bucket tests below).
  let resolved = CachePaths.resolve(sampleInputs())
  #expect(resolved.dependency.contains("/h/Library/Caches/swift-mk/SourcePackages"))
  #expect(resolved.dependency.contains("/h/Library/Caches/swift-mk/ModuleCache"))
  #expect(!resolved.dependency.contains("/h/Library/Caches/swift-mk/CompilationCache"))
}

@Test
func sharedCachesOmittedWhenDisabled() {
  let resolved = CachePaths.resolve(
    sampleInputs(spmCachePath: nil, moduleCachePath: nil, xcodeCachePath: nil))
  #expect(!resolved.dependency.contains("/h/Library/Caches/swift-mk/SourcePackages"))
  #expect(!resolved.dependency.contains("/h/Library/Caches/swift-mk/ModuleCache"))
  #expect(!resolved.compile.contains("/h/Library/Caches/swift-mk/CompilationCache"))
}

@Test
func buildBucketKeepsLocalBuildDirs() {
  let resolved = CachePaths.resolve(sampleInputs())
  for expected in [
    ".build", "Tools/.build",
    ".make/swift-mk-build",
  ] {
    #expect(resolved.build.contains(expected), "missing \(expected)")
  }
}

@Test
func buildBucketUsesResolvedDerivedDataRoot() {
  // The engine knows the real DerivedData root, so it emits that one root's
  // subdirs rather than the four guessed roots the shell script hardcoded.
  let resolved = CachePaths.resolve(sampleInputs())
  for expected in [
    "/ws/.derived-data/Build/Intermediates.noindex",
    "/ws/.derived-data/Index.noindex",
    "/ws/.derived-data/SourcePackages",
  ] {
    #expect(resolved.build.contains(expected), "missing \(expected)")
  }
}

@Test
func compilationCacheIsACompileBucketEntryOutsideDerivedData() {
  // The CAS store is the shared content-addressed path, NOT a DerivedData subdir, so
  // the dead-code build's `rm -rf` of DerivedData cannot destroy it and cross-run
  // replay survives. It is a build product, so it lives in the compile bucket (which
  // the CI plan keys as a rolling per-writer cache) and never in the build bucket
  // (no DerivedData CompilationCache.noindex entry).
  let resolved = CachePaths.resolve(sampleInputs())
  #expect(resolved.compile.contains("/h/Library/Caches/swift-mk/CompilationCache"))
  #expect(!resolved.dependency.contains("/h/Library/Caches/swift-mk/CompilationCache"))
  #expect(!resolved.build.contains("/ws/.derived-data/CompilationCache.noindex"))
  #expect(!resolved.build.contains { $0.hasSuffix("/CompilationCache.noindex") })
}

@Test
func compilationCacheFallsBackToDerivedDataWhenSharedPathDisabled() {
  // SWIFT_MK_XCODE_CACHE_PATH=off -> resolvedSharedCachePath returns nil, so Xcode keeps
  // the CAS at its in-DerivedData default. resolve must still cache it there, so the
  // opt-out path does not silently lose cross-run CAS persistence.
  let resolved = CachePaths.resolve(sampleInputs(xcodeCachePath: nil))
  #expect(resolved.build.contains("/ws/.derived-data/CompilationCache.noindex"))
  #expect(!resolved.compile.contains("/h/Library/Caches/swift-mk/CompilationCache"))
}

@Test
func extraPathsLiveInDedicatedExtraBucket() {
  let resolved = CachePaths.resolve(sampleInputs(extraPaths: ["custom/dir", "another/dir"]))
  #expect(resolved.extra == ["custom/dir", "another/dir"])
  #expect(!resolved.build.contains("custom/dir"))
  #expect(!resolved.build.contains("another/dir"))
}

@Test
func swiftpmCompileCacheIsACompileBucketEntry() {
  // The SwiftPM CAS store is a build product, the SwiftPM peer of the Xcode CAS, so it
  // lives in the compile bucket, never the dependency or build bucket.
  let resolved = CachePaths.resolve(
    sampleInputs(swiftpmCachePath: "/h/Library/Caches/swift-mk/SwiftPMCompilationCache"))
  #expect(resolved.compile.contains("/h/Library/Caches/swift-mk/SwiftPMCompilationCache"))
  #expect(!resolved.dependency.contains("/h/Library/Caches/swift-mk/SwiftPMCompilationCache"))
  #expect(!resolved.build.contains("/h/Library/Caches/swift-mk/SwiftPMCompilationCache"))
}

@Test
func swiftpmCacheOmittedFromCompileWhenNil() {
  let resolved = CachePaths.resolve(sampleInputs(swiftpmCachePath: nil))
  #expect(!resolved.compile.contains { $0.contains("SwiftPMCompilationCache") })
  #expect(!resolved.dependency.contains { $0.contains("SwiftPMCompilationCache") })
}
