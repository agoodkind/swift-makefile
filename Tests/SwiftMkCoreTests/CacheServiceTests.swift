//
//  CacheServiceTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-24.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - CacheServiceTests

enum CacheServiceTests {}

@Test
func cleanRefusesPathsOutsideKnownCacheRoots() {
  // Reads the process working directory, so serialize against the gate tests that
  // temporarily chdir into a scratch checkout.
  TestGlobalLock.withLock {
    let home = Env.get("HOME", FileManager.default.homeDirectoryForCurrentUser.path)
    let cwd = FileManager.default.currentDirectoryPath
    // The filesystem root, $HOME, and the workspace itself are never removable, nor is
    // a sibling tree a misconfigured EXTRA_CACHE_PATHS (`.`, `..`) could resolve to.
    #expect(!CacheService.isWithinSafeRoots("/"))
    #expect(!CacheService.isWithinSafeRoots(""))
    #expect(!CacheService.isWithinSafeRoots("/usr/local/bin"))
    #expect(!CacheService.isWithinSafeRoots(home))
    #expect(!CacheService.isWithinSafeRoots(cwd))
    #expect(
      !CacheService.isWithinSafeRoots(
        (cwd as NSString).deletingLastPathComponent + "/other-repo"))
    #expect(!CacheService.isWithinSafeRoots("\(home)/Sites/some-project"))
  }
}

@Test
func cleanAllowsKnownCacheRoots() {
  // Reads the process working directory, so serialize against the gate tests that
  // temporarily chdir into a scratch checkout.
  TestGlobalLock.withLock {
    let home = Env.get("HOME", FileManager.default.homeDirectoryForCurrentUser.path)
    let cwd = FileManager.default.currentDirectoryPath
    #expect(CacheService.isWithinSafeRoots("\(home)/Library/Caches/swift-mk/ModuleCache"))
    #expect(CacheService.isWithinSafeRoots("\(home)/.local/share/mise/installs"))
    #expect(CacheService.isWithinSafeRoots("\(cwd)/.build"))
    #expect(CacheService.isWithinSafeRoots("\(cwd)/.derived-data/Index.noindex"))
  }
}

@Test
func customDerivedDataOutsideBoundaryIsNotCleanable() {
  // A consumer-set SWIFT_MK_DERIVED_DATA outside $HOME/workspace must not enter the
  // cleanable allowlist, or cache clean could delete an unrelated tree.
  #expect(
    CacheService.boundedDerivedDataRoot("/opt/external/.derived-data", home: "/h", cwd: "/ws")
      == nil)
  #expect(
    CacheService.boundedDerivedDataRoot("/ws/.derived-data", home: "/h", cwd: "/ws")
      == "/ws/.derived-data")
  // The workspace root itself (no subpath) is not a cleanable DerivedData root.
  #expect(CacheService.boundedDerivedDataRoot("/ws", home: "/h", cwd: "/ws") == nil)
}

@Test
func verifyGateOwnsTheCompileCache() {
  // verify compiles the product and test targets once and runs the source-only lints
  // against that build, so it owns and saves the rolling compile cache the same as
  // build. A non-compiling lint gate must not, or it would overwrite a compiling
  // sibling's pile with a partial one.
  #expect(CacheService.isCompileWriterGate("verify"))
  #expect(CacheService.isCompileWriterGate("verify-build"))
  #expect(CacheService.isCompileWriterGate("build"))
  #expect(CacheService.isCompileWriterGate("test"))
  // The release build compiles the commit Verify gated, and its restore keys fall
  // back to the family pile, so it must participate or every release compiles cold.
  #expect(CacheService.isCompileWriterGate("release-build"))
  #expect(!CacheService.isCompileWriterGate("lint-format"))
  #expect(!CacheService.isCompileWriterGate("quality"))
  // An unnamed gate stays a non-writer: a job that forgets to name itself must not
  // save an empty pile over a full one.
  #expect(!CacheService.isCompileWriterGate(""))
}

@Test
func resolveCacheWriteWritesOnlyOnDefaultBranchUnlessOverridden() {
  #expect(
    CacheService.resolveCacheWrite(
      explicit: "", ref: "refs/heads/main", defaultBranch: "main"))
  #expect(
    !CacheService.resolveCacheWrite(
      explicit: "", ref: "refs/pull/42/merge", defaultBranch: "main"))
  #expect(
    CacheService.resolveCacheWrite(
      explicit: "true", ref: "refs/heads/agoodkind/safari-app", defaultBranch: "master"))
  #expect(
    !CacheService.resolveCacheWrite(
      explicit: "false", ref: "refs/heads/main", defaultBranch: "main"))
}

@Test
func portablePathsRewritesOnlyHomePrefixedPaths() {
  let resolved = CachePaths.Resolved(
    dependency: [
      "/Users/admin/Library/Caches/org.swift.swiftpm",
      "/Volumes/My Shared Files/cache",
    ],
    build: [".build", "/Users/admin2/Library/Caches/swift-mk"],
    compile: ["/Users/admin"],
    ccache: ["/Users/admin/Library/Caches/ccache"],
    extra: ["~/.cache/custom", "/tmp/scratch"])
  let portable = CacheService.portablePaths(resolved, home: "/Users/admin/")

  #expect(
    portable.dependency == [
      "~/Library/Caches/org.swift.swiftpm",
      "/Volumes/My Shared Files/cache",
    ])
  #expect(portable.build == [".build", "/Users/admin2/Library/Caches/swift-mk"])
  #expect(portable.compile == ["~"])
  #expect(portable.ccache == ["~/Library/Caches/ccache"])
  #expect(portable.extra == ["~/.cache/custom", "/tmp/scratch"])
}
