//
//  SwiftCheckCoreTests.swift
//  SwiftCheckCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-24.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftCheckCore

// MARK: - SwiftCheckCore Tests

@Test
func scanFindsAnyTypeUsage() throws {
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Sample.swift").path
  try "struct Sample { let payload: Any }\n".write(
    toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.noAny])

  #expect(violations.count == 1)
  #expect(violations.first?.rule == .noAny)
}

@Test
func scanFindsDetachedTaskUsage() throws {
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Sample.swift").path
  try "func startWork() { Task.detached { } }\n".write(
    toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.taskDetached])

  #expect(violations.count == 1)
  #expect(violations.first?.rule == .taskDetached)
}

// MARK: - Build-tool fixtures

// Fixtures hold the build-tool literal at file scope inside a larger string, so the
// test file itself does not trip the exact-match rule while still exercising it.
private let unroutedBuildFixture =
  "func build() { run(\"xcodebuild\", arguments) }\n"
private let dataMentionFixture =
  "let generator = \"xcodebuild\"\n"

@Test
func scanFlagsUnroutedBuildToolCall() throws {
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Build.swift").path
  try unroutedBuildFixture.write(toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.unroutedBuildTooling])

  #expect(violations.count == 1)
  #expect(violations.first?.rule == .unroutedBuildTooling)
}

@Test
func scanAllowsBuildToolNameAsData() throws {
  // No opt-out: only an invocation is flagged, never a tool name used as a value.
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Generator.swift").path
  try dataMentionFixture.write(toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.unroutedBuildTooling])

  #expect(violations.isEmpty)
}

// MARK: - swift build/run/test fixtures

// A `swift` spawn whose following argument is a compiling subcommand must route
// through the engine SwiftPM chokepoint. Fixtures hold the call inside a file-scope
// string so the test file itself does not trip the rule.
private let unroutedSwiftBuildFixture =
  "func build() { run(\"swift\", [\"build\", \"-c\", \"release\"]) }\n"
private let unroutedSwiftTestFixture =
  "func test() { run(\"swift\", [\"test\"]) }\n"
private let unroutedSwiftRunFixture =
  "func run() { shell(\"swift\", [\"run\", \"tool\"]) }\n"
private let unroutedSwiftBuildFlatArrayFixture =
  "func go() { spawn([\"swift\", \"build\", \"--product\", \"x\"]) }\n"
private let allowedSwiftPackageFixture =
  "func clean() { run(\"swift\", [\"package\", \"clean\"]) }\n"
private let allowedSwiftScriptFixture =
  "func script() { run(\"swift\", [\"Tools/Build.swift\"]) }\n"
private let allowedComputedSubcommandFixture =
  "func go(subcommand: String) { run(\"swift\", [subcommand, \"build\"]) }\n"
private let allowedInterpolatedExecutableFixture =
  "func go(x: String) { run(\"sw\\(x)ift\", [\"build\"]) }\n"
private let allowedInterpolatedSubcommandFixture =
  "func go(x: String) { run(\"swift\", [\"bui\\(x)ld\"]) }\n"

@Test
func scanFlagsUnroutedSwiftBuildRunTest() throws {
  for fixture in [
    unroutedSwiftBuildFixture, unroutedSwiftTestFixture, unroutedSwiftRunFixture,
  ] {
    let temporaryDirectory = try createTemporaryDirectory()
    let filePath = temporaryDirectory.appendingPathComponent("Spawn.swift").path
    try fixture.write(toFile: filePath, atomically: true, encoding: .utf8)

    let violations = try scan(paths: [filePath], enabledRules: [.unroutedBuildTooling])

    #expect(violations.count == 1)
    #expect(violations.first?.rule == .unroutedBuildTooling)
  }
}

@Test
func scanFlagsUnroutedSwiftBuildInFlatArray() throws {
  // An array literal passed directly to a call is an invocation, so the
  // executable-then-subcommand pair `["swift", "build", ...]` is flagged.
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Spawn.swift").path
  try unroutedSwiftBuildFlatArrayFixture.write(
    toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.unroutedBuildTooling])

  #expect(violations.count == 1)
  #expect(violations.first?.rule == .unroutedBuildTooling)
}

@Test
func scanAllowsComputedFirstSubcommand() throws {
  // The first array element is computed, so the subcommand is unknown at scan time.
  // The rule reads only the first element and does not skip ahead to the later "build"
  // literal, so a dynamic subcommand is not flagged on the strength of its argument.
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Computed.swift").path
  try allowedComputedSubcommandFixture.write(toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.unroutedBuildTooling])

  #expect(violations.isEmpty)
}

@Test
func scanAllowsInterpolatedExecutableAndSubcommand() throws {
  // An interpolated executable or subcommand literal has no static value, so its
  // concatenated plain segments ("swift", "build") must not be read as the banned
  // literal and flagged.
  for fixture in [allowedInterpolatedExecutableFixture, allowedInterpolatedSubcommandFixture] {
    let temporaryDirectory = try createTemporaryDirectory()
    let filePath = temporaryDirectory.appendingPathComponent("Interpolated.swift").path
    try fixture.write(toFile: filePath, atomically: true, encoding: .utf8)

    let violations = try scan(paths: [filePath], enabledRules: [.unroutedBuildTooling])

    #expect(violations.isEmpty)
  }
}

@Test
func scanAllowsSwiftPackageAndScript() throws {
  for fixture in [allowedSwiftPackageFixture, allowedSwiftScriptFixture] {
    let temporaryDirectory = try createTemporaryDirectory()
    let filePath = temporaryDirectory.appendingPathComponent("Allowed.swift").path
    try fixture.write(toFile: filePath, atomically: true, encoding: .utf8)

    let violations = try scan(paths: [filePath], enabledRules: [.unroutedBuildTooling])

    #expect(violations.isEmpty)
  }
}

// MARK: - Fragile package path fixtures

// Fixtures hold the `.package(path: ...)` call inside a file-scope string, so the call
// is parsed as string content and the test file itself does not trip the rule.
private let fragileSelfPathFixture =
  "let dependency: Package.Dependency = .package(path: \"..\")\n"
private let robustSelfPathFixture =
  "let dependency: Package.Dependency = .package(path: \"../.make/dev/iphone-cell-tunnel\")\n"

@Test
func scanFlagsFragileSelfPackagePath() throws {
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Manifest.swift").path
  try fragileSelfPathFixture.write(toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.fragilePackagePath])

  #expect(violations.count == 1)
  #expect(violations.first?.rule == .fragilePackagePath)
}

@Test
func scanAllowsRobustSymlinkPackagePath() throws {
  // The worktree-robust form routes through `../.make/dev/<name>`, which is allowed.
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Manifest.swift").path
  try robustSelfPathFixture.write(toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.fragilePackagePath])

  #expect(violations.isEmpty)
}

// MARK: - Boundary log fixtures

// A function that spawns a process without a structured log. Held at file scope so
// the rule sees it through a written fixture file, where the file name alone decides
// whether the production-only rule applies.
private let boundaryWithoutLogFixture =
  "func openConfig() { let result = Shell.run(\"cat\", [\"config\"]) }\n"

@Test
func scanFlagsBoundaryFunctionMissingLogInProductionFile() throws {
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("Boundary.swift").path
  try boundaryWithoutLogFixture.write(toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.missingBoundaryLog])

  #expect(violations.count == 1)
  #expect(violations.first?.rule == .missingBoundaryLog)
}

@Test
func scanSkipsBoundaryLogInTestFile() throws {
  // Boundary logging is a production concern, so a test that calls a boundary to
  // exercise it is out of scope, the same way `sleep_in_production` skips tests.
  let temporaryDirectory = try createTemporaryDirectory()
  let filePath = temporaryDirectory.appendingPathComponent("SampleTests.swift").path
  try boundaryWithoutLogFixture.write(toFile: filePath, atomically: true, encoding: .utf8)

  let violations = try scan(paths: [filePath], enabledRules: [.missingBoundaryLog])

  #expect(violations.isEmpty)
}

@Test
func isTestPathAcceptsRepoRootRelativeTestsDirectory() {
  // The gate scans repo-root-relative paths in CI, so a helper file under Tests/ whose
  // name does not end in Tests.swift (a harness or support file) must still count as a
  // test path. The embedded `/Tests/` match misses this leading-prefix form.
  #expect(isTestPath("Tests/SwiftMkCoreTests/ResolveHarness.swift"))
  #expect(isTestPath("/repo/Tests/SwiftMkCoreTests/ResolveHarness.swift"))
  #expect(isTestPath("Tests/SwiftMkCoreTests/ToolchainBuildScriptTests.swift"))
  #expect(!isTestPath("Sources/SwiftMkCore/Toolchain.swift"))
}

#if os(macOS)
  @Test
  func cachedFindingsRequireMatchingAnalyzerRulesPathAndSource() throws {
    let directory = try createTemporaryDirectory()
    let url = directory.appendingPathComponent("cache.json")
    let binary = Data("first build".utf8)
    let path = "Sources/Boundary.swift"
    let source = boundaryWithoutLogFixture
    let rules: Set<Rule> = [.missingBoundaryLog]
    let cache = FileAnalysisCache(url: url, rules: rules, binary: binary)
    let expected = cache.findings(path: path, source: source) {
      auditFile(path: path, sourceText: source, enabledRules: rules)
    }
    #expect(expected.count == 1)
    cache.save()

    let next = FileAnalysisCache(url: url, rules: rules, binary: binary)
    let reused = next.findings(path: path, source: source) {
      Issue.record("The analyzer parsed an unchanged file again.")
      return []
    }
    #expect(reused == expected)
    let moved = next.findings(path: "Tests/Boundary.swift", source: source) { [] }
    #expect(moved.isEmpty)
    let edited = next.findings(path: path, source: dataMentionFixture) { [] }
    #expect(edited.isEmpty)

    let otherRules = FileAnalysisCache(url: url, rules: [.forceTry], binary: binary)
    let reconfigured = otherRules.findings(path: path, source: source) { [] }
    #expect(reconfigured.isEmpty)
    let rebuilt = FileAnalysisCache(url: url, rules: rules, binary: Data("next build".utf8))
    let upgraded = rebuilt.findings(path: path, source: source) { [] }
    #expect(upgraded.isEmpty)
    try FileManager.default.removeItem(at: directory)
  }

  @Test
  func scanUpdatesCachedFilesAndRecoversFromInvalidCache() throws {
    let directory = try createTemporaryDirectory()
    let file = directory.appendingPathComponent("Boundary.swift")
    let cache = directory.appendingPathComponent("cache.json")
    func findings() throws -> [Violation] {
      try scan(paths: [directory.path], enabledRules: [.missingBoundaryLog], cacheURL: cache)
    }
    try dataMentionFixture.write(to: file, atomically: true, encoding: .utf8)
    #expect(try findings().isEmpty)
    try boundaryWithoutLogFixture.write(to: file, atomically: true, encoding: .utf8)
    let expected = try findings()
    #expect(expected.count == 1)
    #expect(try findings() == expected)
    try Data("invalid cache".utf8).write(to: cache)
    #expect(try findings() == expected)
    try FileManager.default.removeItem(at: file)
    #expect(try findings().isEmpty)
    try FileManager.default.removeItem(at: directory)
  }
#endif

private func createTemporaryDirectory() throws -> URL {
  let directoryURL = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
  return directoryURL
}
