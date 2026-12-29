//
//  CacheOutputTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-24.
//  Copyright © 2026, all rights reserved.
//

import Testing

@testable import SwiftMkCore

// MARK: - CacheOutputTests

enum CacheOutputTests {}

@Test
func githubOutputMatchesActionsCacheFormat() {
  let plan = CachePlan.Result(
    dependencyCacheEnabled: true,
    buildCacheEnabled: false,
    compileCacheEnabled: true,
    dependencyKey: "dk",
    dependencyRestoreKeys: ["rk"],
    buildKey: "bk",
    buildRestoreKeys: [],
    compileKey: "ck",
    compileRestoreKeys: ["cw-", "cf-"],
    ccacheCacheEnabled: true,
    extraCacheEnabled: true,
    cacheWrite: false,
    ccacheKey: "cck",
    ccacheRestoreKeys: ["ccr-"],
    extraKey: "ek",
    extraRestoreKeys: ["er-"])
  let paths = CachePaths.Resolved(
    dependency: ["/a", "/b"], build: ["/c"], compile: ["/cas"], ccache: ["/cc"], extra: ["/ex"])
  let expected = """
    dependency-cache-enabled=true
    ccache-cache-enabled=true
    extra-cache-enabled=true
    build-cache-enabled=false
    compile-cache-enabled=true
    cache-write=false
    dependency-key=dk
    dependency-restore-keys<<CACHE_KEYS
    rk
    CACHE_KEYS
    ccache-key=cck
    ccache-restore-keys<<CACHE_KEYS
    ccr-
    CACHE_KEYS
    extra-key=ek
    extra-restore-keys<<CACHE_KEYS
    er-
    CACHE_KEYS
    build-key=bk
    build-restore-keys<<CACHE_KEYS
    CACHE_KEYS
    compile-key=ck
    compile-restore-keys<<CACHE_KEYS
    cw-
    cf-
    CACHE_KEYS
    dependency-paths<<CACHE_PATHS
    /a
    /b
    CACHE_PATHS
    ccache-paths<<CACHE_PATHS
    /cc
    CACHE_PATHS
    extra-paths<<CACHE_PATHS
    /ex
    CACHE_PATHS
    build-paths<<CACHE_PATHS
    /c
    CACHE_PATHS
    compile-paths<<CACHE_PATHS
    /cas
    CACHE_PATHS

    """
  #expect(CacheOutput.githubOutput(plan: plan, paths: paths) == expected)
}

@Test
func githubOutputEmitsEmptyRestoreKeyBlock() {
  let plan = CachePlan.Result(
    dependencyCacheEnabled: false,
    buildCacheEnabled: false,
    compileCacheEnabled: false,
    dependencyKey: "dk",
    dependencyRestoreKeys: [],
    buildKey: "bk",
    buildRestoreKeys: [],
    compileKey: "ck",
    compileRestoreKeys: [])
  let output = CacheOutput.githubOutput(
    plan: plan, paths: CachePaths.Resolved(dependency: [], build: [], compile: []))
  // An empty list still emits the open/close delimiters so the action reads "".
  #expect(output.contains("dependency-restore-keys<<CACHE_KEYS\nCACHE_KEYS\n"))
  #expect(output.contains("build-restore-keys<<CACHE_KEYS\nCACHE_KEYS\n"))
  #expect(output.contains("compile-restore-keys<<CACHE_KEYS\nCACHE_KEYS\n"))
}

@Test
func compileCacheReportedDisabledWhenNoCompilePaths() {
  // A builder gate with caching on sets compileCacheEnabled, but if both CAS stores
  // resolve to nil the compile bucket is empty; actions/cache fails on an empty path,
  // so the emitted flag must be false to skip the step.
  let plan = CachePlan.Result(
    dependencyCacheEnabled: true,
    buildCacheEnabled: true,
    compileCacheEnabled: true,
    dependencyKey: "dk",
    dependencyRestoreKeys: [],
    buildKey: "bk",
    buildRestoreKeys: [],
    compileKey: "ck",
    compileRestoreKeys: ["cf-"],
    ccacheCacheEnabled: true,
    extraCacheEnabled: true)
  let output = CacheOutput.githubOutput(
    plan: plan,
    paths: CachePaths.Resolved(
      dependency: ["/a"], build: ["/b"], compile: [], ccache: [], extra: []))
  #expect(output.contains("compile-cache-enabled=false\n"))
  #expect(output.contains("ccache-cache-enabled=false\n"))
  #expect(output.contains("extra-cache-enabled=false\n"))
}

@Test
func githubEnvCarriesTheSameKeysAndPathsAsTheStepOutputs() {
  // The save half of actions/cache runs as a post step and re-evaluates its inputs,
  // where a step-output expression can come back empty; the cache steps therefore read
  // the plan from the job environment. Both copies must describe the same plan, or a
  // restore and its save would disagree about what is being cached.
  let plan = CachePlan.Result(
    dependencyCacheEnabled: true,
    buildCacheEnabled: true,
    compileCacheEnabled: true,
    dependencyKey: "dk",
    dependencyRestoreKeys: ["dr-"],
    buildKey: "bk",
    buildRestoreKeys: [],
    compileKey: "ck",
    compileRestoreKeys: ["cw-", "cf-"],
    ccacheCacheEnabled: true,
    extraCacheEnabled: true,
    ccacheKey: "cck",
    ccacheRestoreKeys: ["ccr-"],
    extraKey: "ek",
    extraRestoreKeys: ["er-"])
  let paths = CachePaths.Resolved(
    dependency: ["/a", "/b"], build: ["/c"], compile: ["/cas"], ccache: ["/cc"], extra: ["/ex"])
  let environment = CacheOutput.githubEnv(plan: plan, paths: paths)

  #expect(environment.contains("SWIFT_MK_CACHE_COMPILE_KEY=ck\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_COMPILE_PATHS<<CACHE_PATHS\n/cas\nCACHE_PATHS\n"))
  #expect(
    environment.contains("SWIFT_MK_CACHE_COMPILE_RESTORE_KEYS<<CACHE_KEYS\ncw-\ncf-\nCACHE_KEYS\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_DEPENDENCY_KEY=dk\n"))
  #expect(
    environment.contains("SWIFT_MK_CACHE_DEPENDENCY_PATHS<<CACHE_PATHS\n/a\n/b\nCACHE_PATHS\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_CCACHE_KEY=cck\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_CCACHE_PATHS<<CACHE_PATHS\n/cc\nCACHE_PATHS\n"))
  #expect(
    environment.contains("SWIFT_MK_CACHE_CCACHE_RESTORE_KEYS<<CACHE_KEYS\nccr-\nCACHE_KEYS\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_EXTRA_KEY=ek\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_EXTRA_PATHS<<CACHE_PATHS\n/ex\nCACHE_PATHS\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_EXTRA_RESTORE_KEYS<<CACHE_KEYS\ner-\nCACHE_KEYS\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_BUILD_KEY=bk\n"))
  #expect(environment.contains("SWIFT_MK_CACHE_BUILD_PATHS<<CACHE_PATHS\n/c\nCACHE_PATHS\n"))
  // An empty list still emits both delimiters, so the action reads "" rather than
  // inheriting whatever a previous step left in the variable.
  #expect(environment.contains("SWIFT_MK_CACHE_BUILD_RESTORE_KEYS<<CACHE_KEYS\nCACHE_KEYS\n"))
}

@Test
func githubEnvDelimiterAvoidsCollisionWithValues() {
  let plan = CachePlan.Result(
    dependencyCacheEnabled: true,
    buildCacheEnabled: true,
    compileCacheEnabled: false,
    dependencyKey: "dk",
    dependencyRestoreKeys: [],
    buildKey: "bk",
    buildRestoreKeys: [],
    compileKey: "ck",
    compileRestoreKeys: [])
  let paths = CachePaths.Resolved(
    dependency: [], build: ["CACHE_PATHS", "real/path"], compile: [])
  let environment = CacheOutput.githubEnv(plan: plan, paths: paths)
  #expect(
    environment.contains(
      "SWIFT_MK_CACHE_BUILD_PATHS<<CACHE_PATHS_EOF\nCACHE_PATHS\nreal/path\nCACHE_PATHS_EOF\n"))
}

@Test
func githubOutputDelimiterAvoidsCollisionWithValues() {
  // A path value equal to the base delimiter (e.g. from EXTRA_CACHE_PATHS) must not end
  // the heredoc block early; the delimiter is extended until no value line matches.
  let plan = CachePlan.Result(
    dependencyCacheEnabled: true,
    buildCacheEnabled: true,
    compileCacheEnabled: false,
    dependencyKey: "dk",
    dependencyRestoreKeys: [],
    buildKey: "bk",
    buildRestoreKeys: [],
    compileKey: "ck",
    compileRestoreKeys: [])
  let paths = CachePaths.Resolved(
    dependency: [], build: ["CACHE_PATHS", "real/path"], compile: [])
  let output = CacheOutput.githubOutput(plan: plan, paths: paths)
  // The build-paths block opens and closes with the extended delimiter, and the literal
  // value is preserved on its own line between them.
  let expectedBlock = "build-paths<<CACHE_PATHS_EOF\nCACHE_PATHS\nreal/path\nCACHE_PATHS_EOF\n"
  #expect(output.contains(expectedBlock))
}

@Test
func githubOutputAndEnvRewriteHomePrefixToTilde() {
  let plan = CachePlan.Result(
    dependencyCacheEnabled: true,
    buildCacheEnabled: true,
    compileCacheEnabled: true,
    dependencyKey: "dk",
    dependencyRestoreKeys: [],
    buildKey: "bk",
    buildRestoreKeys: [],
    compileKey: "ck",
    compileRestoreKeys: [],
    ccacheCacheEnabled: true,
    extraCacheEnabled: true,
    cacheWrite: true,
    ccacheKey: "cck",
    ccacheRestoreKeys: [],
    extraKey: "ek",
    extraRestoreKeys: [])
  let paths = CachePaths.Resolved(
    dependency: ["/Users/admin/Library/Caches/org.swift.swiftpm"],
    build: [".derived-data"],
    compile: ["/Users/admin/Library/Caches/swift-mk/CompilationCache"],
    ccache: ["/Users/admin/Library/Caches/ccache"],
    extra: ["/Users/admin/extra-cache", ".build/arm64-apple-macosx"])
  let output = CacheOutput.githubOutput(plan: plan, paths: paths, home: "/Users/admin")
  let environment = CacheOutput.githubEnv(plan: plan, paths: paths, home: "/Users/admin")

  #expect(
    output.contains("ccache-paths<<CACHE_PATHS\n~/Library/Caches/ccache\nCACHE_PATHS\n"))
  #expect(
    output.contains(
      "extra-paths<<CACHE_PATHS\n~/extra-cache\n.build/arm64-apple-macosx\nCACHE_PATHS\n"))
  #expect(
    environment.contains("SWIFT_MK_CACHE_WRITE=true\n"))
  #expect(
    environment.contains("SWIFT_MK_CACHE_CCACHE_ENABLED=true\n"))
  #expect(
    environment.contains("SWIFT_MK_CACHE_EXTRA_ENABLED=true\n"))
  #expect(
    environment.contains(
      "SWIFT_MK_CACHE_CCACHE_PATHS<<CACHE_PATHS\n~/Library/Caches/ccache\nCACHE_PATHS\n"))
  #expect(
    environment.contains(
      "SWIFT_MK_CACHE_EXTRA_PATHS<<CACHE_PATHS\n~/extra-cache\n.build/arm64-apple-macosx\nCACHE_PATHS\n"
    ))
}
