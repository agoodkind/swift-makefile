//
//  ToolReuseTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ToolReuseTests

enum ToolReuseTests {}

private func installTool(_ name: String, at path: String) throws {
  let fixture = BootstrapHelperRunner.repositoryRoot() + "/Tests/SwiftMkCoreTests/Fixtures/"
  let data = try Data(contentsOf: URL(fileURLWithPath: fixture + name))
  try data.write(to: URL(fileURLWithPath: path), options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
}

@Test
func combinedLintScansOnceAndStillRejectsComplexityFindings() throws {
  try GatedBuildHarness.run { setup in
    let saved = Environment.snapshot(["COMPLEXITY_RULES", "SWIFTLINT_FLAGS"])
    defer { saved.restore() }
    unsetenv("COMPLEXITY_RULES")
    unsetenv("SWIFTLINT_FLAGS")
    try installTool("record-swiftlint.sh", at: setup.root + "/fakebin/swiftlint")
    setenv("LINT_GATES", "lint-swiftlint lint-complexity", 1)
    let context = PathContext.current()
    #expect(!Lint.runLint(context: context))
    let calls = setup.root + "/calls"
    #expect(try String(contentsOfFile: calls, encoding: .utf8) == "full\n")
    #expect(Text.readLines(".make/lint.failed").contains("lint-complexity"))

    setenv("COMPLEXITY_RULES", "custom_rule", 1)
    #expect(!Lint.runLint(context: context))
    #expect(try String(contentsOfFile: calls, encoding: .utf8) == "full\nfull\nrestricted\n")
  }
}

@Test
func capabilityCacheDetectsAReplacedCompiler() throws {
  let directory = try temporaryConsumer()
  defer { removeIfPresent(directory) }
  let helper = BootstrapHelperRunner.repositoryRoot() + "/scripts/swift-mk-capabilities.sh"
  let log = directory + "/calls"
  let environment = ["PATH": directory + ":/usr/bin:/bin", "PROBE_LOG": log]
  for name in ["swift", "swiftc", "clang", "xcodebuild"] {
    try installTool("record-probe.sh", at: directory + "/" + name)
  }
  func detect() throws -> String {
    let result = Shell.run("/bin/bash", [helper, directory], environment: environment)
    try #require(result.status == 0, Comment(rawValue: result.stderr))
    return result.stdout
  }
  let first = try detect()
  #expect(first.contains("27 YES YES --manifest-cache shared"))
  #expect(try detect() == first)
  #expect(Text.readLines(log).count == 1)
  try installTool("record-probe.sh", at: directory + "/swiftc")
  #expect(try detect() == first)
  #expect(Text.readLines(log).count == 2)
}
