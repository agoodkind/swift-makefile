//
//  ResolveSwiftMkScriptTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ResolveSwiftMkScriptTests

enum ResolveSwiftMkScriptTests {
  @Test
  static func buildScriptHonorsScratchPathOverrideAndDefault() throws {
    try withTemporaryDirectory { directory in
      let harness = try makeFakeToolchainHarness(in: directory)
      let outputPath = directory.appendingPathComponent("out/swift-mk").path
      let overrideScratch = directory.appendingPathComponent("custom-scratch").path

      let overrideResult = runSwiftMkBuild(
        harness: harness,
        outputPath: outputPath,
        extraEnvironment: ["SWIFT_MK_BUILD_SCRATCH_PATH": overrideScratch])
      #expect(overrideResult.status == 0, "stderr: \(overrideResult.stderr)")

      let defaultOutputPath = directory.appendingPathComponent("default-out/swift-mk").path
      let defaultResult = runSwiftMkBuild(
        harness: harness,
        outputPath: defaultOutputPath,
        extraEnvironment: [:])
      #expect(defaultResult.status == 0, "stderr: \(defaultResult.stderr)")

      let observedScratches = try readLines(at: harness.scratchLog)
      #expect(
        observedScratches == [overrideScratch, directory.path + "/default-out/swift-mk-build"])
    }
  }

  @Test
  static func poolResolveScriptPublishesAndRestoresSharedBinary() throws {
    try withTemporaryDirectory { directory in
      let harness = try makeFakeToolchainHarness(in: directory)
      let poolCache = directory.appendingPathComponent("pool-cache", isDirectory: true)
      let runnerTemp = directory.appendingPathComponent("runner-temp", isDirectory: true)
      let homeOne = directory.appendingPathComponent("home-one", isDirectory: true)
      let homeTwo = directory.appendingPathComponent("home-two", isDirectory: true)
      let envOne = directory.appendingPathComponent("github-env-one")
      let envTwo = directory.appendingPathComponent("github-env-two")
      let fileManager = FileManager.default
      try fileManager.createDirectory(at: poolCache, withIntermediateDirectories: true)
      try fileManager.createDirectory(at: runnerTemp, withIntermediateDirectories: true)
      try fileManager.createDirectory(at: homeOne, withIntermediateDirectories: true)
      try fileManager.createDirectory(at: homeTwo, withIntermediateDirectories: true)
      fileManager.createFile(atPath: envOne.path, contents: Data())
      fileManager.createFile(atPath: envTwo.path, contents: Data())

      let firstRun = runPoolResolve(
        harness: harness,
        home: homeOne.path,
        poolCache: poolCache.path,
        runnerTemp: runnerTemp.path,
        githubEnv: envOne.path)
      #expect(firstRun.status == 0, "stderr: \(firstRun.stderr)")
      #expect(try readLines(at: harness.buildLog).count == 1)
      #expect(try readLines(at: harness.scratchLog) == [runnerTemp.path + "/swift-mk-build"])

      let sharedEntry = poolCache.appendingPathComponent("swift-mk-ci-toolchain/test-hash-v1")
      #expect(fileManager.isExecutableFile(atPath: sharedEntry.path + "/swift-mk"))
      #expect(
        fileManager.fileExists(
          atPath: sharedEntry.path + "/swift-makefile_SwiftMkCore.bundle/swiftlint.yml"))

      let secondRun = runPoolResolve(
        harness: harness,
        home: homeTwo.path,
        poolCache: poolCache.path,
        runnerTemp: runnerTemp.path,
        githubEnv: envTwo.path)
      #expect(secondRun.status == 0, "stderr: \(secondRun.stderr)")
      #expect(try readLines(at: harness.buildLog).count == 1)

      let restoredDir = homeTwo.path + "/.swift-mk-ci-toolchain/test-hash-v1"
      #expect(fileManager.isExecutableFile(atPath: restoredDir + "/swift-mk"))
      #expect(
        fileManager.fileExists(
          atPath: restoredDir + "/swift-makefile_SwiftMkCore.bundle/swiftlint.yml"))
      let envTwoText = try String(contentsOf: envTwo, encoding: .utf8)
      #expect(envTwoText.contains("SWIFT_MK_BIN=\(restoredDir)/swift-mk"))
      #expect(envTwoText.contains("SWIFT_MK_BIN_VERIFIED=1"))
    }
  }

  private struct FakeHarness {
    let packageDirectory: URL
    let fakeBinDirectory: URL
    let stagedBuildDirectory: URL
    let scratchLog: URL
    let buildLog: URL
  }

  private static func makeFakeToolchainHarness(in directory: URL) throws -> FakeHarness {
    let fileManager = FileManager.default
    let packageDirectory = directory.appendingPathComponent("repo", isDirectory: true)
    let scriptsDirectory = packageDirectory.appendingPathComponent("scripts", isDirectory: true)
    let fakeBinDirectory = directory.appendingPathComponent("fake-bin", isDirectory: true)
    let stagedBuildDirectory = directory.appendingPathComponent("staged-build", isDirectory: true)
    try fileManager.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: fakeBinDirectory, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: stagedBuildDirectory, withIntermediateDirectories: true)

    try "manifest\n".write(
      to: packageDirectory.appendingPathComponent("Package.swift"),
      atomically: true,
      encoding: .utf8)
    try fileManager.copyItem(
      at: repoRoot().appendingPathComponent("scripts/swift-mk-build.sh"),
      to: scriptsDirectory.appendingPathComponent("swift-mk-build.sh"))
    let fakeSwiftTarget = fakeBinDirectory.appendingPathComponent("swift")
    try fileManager.copyItem(
      at: fixtureURL("fake-swift-build.sh"),
      to: fakeSwiftTarget)
    try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSwiftTarget.path)

    return FakeHarness(
      packageDirectory: packageDirectory,
      fakeBinDirectory: fakeBinDirectory,
      stagedBuildDirectory: stagedBuildDirectory,
      scratchLog: directory.appendingPathComponent("scratch.log"),
      buildLog: directory.appendingPathComponent("build.log"))
  }

  private static func runSwiftMkBuild(
    harness: FakeHarness,
    outputPath: String,
    extraEnvironment: [String: String]
  ) -> Shell.Result {
    let scriptPath = harness.packageDirectory.appendingPathComponent("scripts/swift-mk-build.sh")
    let existingPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    var environment: [String: String] = [
      "PATH": "\(harness.fakeBinDirectory.path):\(existingPath)",
      "SWIFT_MK_BIN": outputPath,
      "SWIFT_MK_BUILD_REPO": harness.packageDirectory.path,
      "FAKE_SWIFT_BIN_DIR": harness.stagedBuildDirectory.path,
      "FAKE_SWIFT_MK_SRC": fixtureURL("fake-swift-mk-bin.sh").path,
      "FAKE_SWIFT_SCRATCH_LOG": harness.scratchLog.path,
      "FAKE_SWIFT_BUILD_LOG": harness.buildLog.path,
    ]
    for (key, value) in extraEnvironment {
      environment[key] = value
    }
    return Shell.run("/bin/bash", [scriptPath.path, "resolve"], environment: environment)
  }

  private static func runPoolResolve(
    harness: FakeHarness,
    home: String,
    poolCache: String,
    runnerTemp: String,
    githubEnv: String
  ) -> Shell.Result {
    let scriptPath = repoRoot().appendingPathComponent(
      ".github/actions/setup-build-env/resolve-swift-mk.sh")
    let existingPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    let environment: [String: String] = [
      "HOME": home,
      "PATH": "\(harness.fakeBinDirectory.path):\(existingPath)",
      "RUNNER_TEMP": runnerTemp,
      "GITHUB_ENV": githubEnv,
      "GITHUB_REPOSITORY": "agoodkind/swift-makefile",
      "SWIFT_MK_POOL": "1",
      "SWIFT_MK_POOL_CACHE_ROOT": poolCache,
      "SWIFT_MK_SRC": harness.packageDirectory.path,
      "SWIFT_MK_SRC_HASH": "test-hash-v1",
      "FAKE_SWIFT_BIN_DIR": harness.stagedBuildDirectory.path,
      "FAKE_SWIFT_MK_SRC": fixtureURL("fake-swift-mk-bin.sh").path,
      "FAKE_SWIFT_SCRATCH_LOG": harness.scratchLog.path,
      "FAKE_SWIFT_BUILD_LOG": harness.buildLog.path,
    ]
    return Shell.run("/bin/bash", [scriptPath.path], environment: environment)
  }

  private static func readLines(at url: URL) throws -> [String] {
    guard FileManager.default.fileExists(atPath: url.path) else {
      return []
    }
    let text = try String(contentsOf: url, encoding: .utf8)
    return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
  }

  private static func fixtureURL(_ name: String) -> URL {
    repoRoot().appendingPathComponent("Tests/SwiftMkCoreTests/Fixtures/\(name)")
  }

  private static func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private static func withTemporaryDirectory(_ run: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swift-mk-resolve-script-\(UUID().uuidString)",
      isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
      let removal = Result {
        try FileManager.default.removeItem(at: directory)
      }
      if case .failure(let error) = removal {
        Issue.record("could not remove temporary directory \(directory.path): \(error)")
      }
    }
    try run(directory)
  }
}
