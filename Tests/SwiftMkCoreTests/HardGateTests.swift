//
//  HardGateTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - HardGateTests

@Suite(.serialized)
enum HardGateTests {
  @Test
  static func passesWhenEveryFakeGateIsClean() throws {
    try GatedBuildHarness.run { setup in
      let ok = Lint.runHardBuildCheck(
        context: PathContext(pwd: setup.root + "/", cwd: setup.root + "/"),
        hooks: GatedBuild.Hooks())
      #expect(ok)
    }
  }

  @Test
  static func ciEnvironmentDoesNotSkipTheDecoupledGate() throws {
    try GatedBuildHarness.run(failSwiftlint: true) { setup in
      let saved = Environment.snapshot([
        "GITHUB_ACTIONS", "GITHUB_RUN_ID",
      ])
      defer { saved.restore() }
      setenv("GITHUB_ACTIONS", "true", 1)
      setenv("GITHUB_RUN_ID", "42", 1)

      let compiled = Box(false)
      let status = GatedBuild.run(
        GatedBuild.Request(
          entry: "release build",
          context: PathContext(pwd: setup.root + "/", cwd: setup.root + "/")
        ) { _ in
          compiled.value = true
          return 0
        })

      // The harness plants a swiftlint violation, so the hard gate must fail and
      // the compile must never run; a compile here would mean the environment
      // skipped the gate.
      #expect(status == Toolchain.gateFailureStatus)
      #expect(!compiled.value)
    }
  }

  @Test
  static func deadcodeFailsClosedForXcodeRepoWithoutCoverage() throws {
    try GatedBuildHarness.run { setup in
      let saved = Environment.snapshot(["SWIFT_MK_XCODE_BUILD"])
      defer { saved.restore() }
      // Mark this an Xcode consumer and drop a project shell on disk. The gate must
      // fail rather than scan a missing or partial index.
      setenv("SWIFT_MK_XCODE_BUILD", "1", 1)
      try FileManager.default.createDirectory(
        atPath: setup.root + "/App.xcodeproj", withIntermediateDirectories: true)
      let ok = LintPolicy.deadcode(
        context: PathContext(pwd: setup.root + "/", cwd: setup.root + "/"))
      #expect(!ok)
    }
  }
}
