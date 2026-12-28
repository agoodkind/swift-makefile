//
//  SwiftcheckTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-09.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - SwiftcheckTests

enum SwiftcheckTests {}

@Test
func analyzerReportsFindingsAndRejectsAnUnknownRule() throws {
  try TestGlobalLock.withLock {
    let saved = Environment.snapshot([
      "SWIFTCHECK_EXTRA_FLAGS", "SWIFTCHECK_EXTRA_EXCLUDE_PATHS",
    ])
    defer { saved.restore() }
    unsetenv("SWIFTCHECK_EXTRA_EXCLUDE_PATHS")
    let root = NSTemporaryDirectory() + "swift-mk-swiftcheck-" + UUID().uuidString
    defer { removeTemporary(root) }
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    let file = root + "/Sample.swift"
    try "let number = Int(\"1\")!\n".write(toFile: file, atomically: true, encoding: .utf8)
    let context = PathContext(pwd: root + "/", cwd: root + "/")

    setenv("SWIFTCHECK_EXTRA_FLAGS", "-force_unwrap", 1)
    let findings = try Swiftcheck.findings(in: [file], context: context)
    #expect(findings.map(\.ruleId) == ["force_unwrap"])
    #expect(findings.map(\.file) == ["Sample.swift"])

    setenv("SWIFTCHECK_EXTRA_FLAGS", "-not_a_rule", 1)
    #expect(throws: Swiftcheck.ScanError.self) {
      try Swiftcheck.findings(in: [file], context: context)
    }
  }
}

@Test
func ruleScopedExclusionDropsOnlyMatchingRuleOnMatchingFile() {
  let filter = Swiftcheck.ExcludeFilter.parse(
    #"unrouted_build_tooling:Sources/SwiftMkCore/Toolchain\.swift"#
  )
  let unroutedToolchain = Finding(
    tool: "swiftcheck-extra",
    ruleId: "unrouted_build_tooling",
    file: "Sources/SwiftMkCore/Toolchain.swift",
    line: 10,
    column: 3,
    severity: .warning,
    message: "route build tooling"
  )
  let silentTryToolchain = Finding(
    tool: "swiftcheck-extra",
    ruleId: "silent_try",
    file: "Sources/SwiftMkCore/Toolchain.swift",
    line: 20,
    column: 3,
    severity: .warning,
    message: "handle try"
  )
  let missingLogToolchain = Finding(
    tool: "swiftcheck-extra",
    ruleId: "missing_boundary_log",
    file: "Sources/SwiftMkCore/Toolchain.swift",
    line: 30,
    column: 3,
    severity: .warning,
    message: "log boundary"
  )
  let unroutedOther = Finding(
    tool: "swiftcheck-extra",
    ruleId: "unrouted_build_tooling",
    file: "Sources/SwiftMkCore/Other.swift",
    line: 40,
    column: 3,
    severity: .warning,
    message: "route build tooling"
  )

  let filtered = filter.filterFindings([
    unroutedToolchain,
    silentTryToolchain,
    missingLogToolchain,
    unroutedOther,
  ])
  #expect(filtered == [silentTryToolchain, missingLogToolchain, unroutedOther])
}

@Test
func excludeFilterTargetsDropsWholePathsAndRetainsRuleScopedTargets() {
  let filter = Swiftcheck.ExcludeFilter.parse(
    #"Sources/Generated,unrouted_build_tooling:Sources/SwiftMkCore/Toolchain\.swift"#
  )
  let targets = [
    "Sources/Generated/Auto.swift",
    "Sources/SwiftMkCore/Toolchain.swift",
    "Sources/SwiftMkCore/Other.swift",
  ]
  #expect(
    filter.filterTargets(targets) == [
      "Sources/SwiftMkCore/Toolchain.swift",
      "Sources/SwiftMkCore/Other.swift",
    ])
}
