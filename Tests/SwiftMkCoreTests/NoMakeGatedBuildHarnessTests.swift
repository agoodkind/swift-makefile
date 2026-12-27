//
//  NoMakeGatedBuildHarnessTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - NoMakeGatedBuildHarnessTests

@Suite(.serialized)
enum NoMakeGatedBuildHarnessTests {
  @Test
  static func gatePassesThenCompileRunsWithoutMake() throws {
    try GatedBuildHarness.run { setup in
      let status = GatedBuild.run(
        GatedBuild.Request(
          entry: "harness build",
          context: PathContext(pwd: setup.root + "/", cwd: setup.root + "/")
        ) { receipt in
          Toolchain.build(GatedBuildHarness.compileRequest(), receipt: receipt)
        })
      #expect(status == 0)
      #expect(FileManager.default.fileExists(atPath: setup.xcodebuildMarker))
    }
  }

  @Test
  static func lintViolationBlocksTheCompile() throws {
    try GatedBuildHarness.run(failSwiftlint: true) { setup in
      let status = GatedBuild.run(
        GatedBuild.Request(
          entry: "harness build",
          context: PathContext(pwd: setup.root + "/", cwd: setup.root + "/")
        ) { receipt in
          Toolchain.build(GatedBuildHarness.compileRequest(), receipt: receipt)
        })
      #expect(status == Toolchain.gateFailureStatus)
      // The gate failed, so the compile never ran and the fake xcodebuild left no
      // marker.
      #expect(!FileManager.default.fileExists(atPath: setup.xcodebuildMarker))
    }
  }

  @Test
  static func toolchainRunsWithoutABuildStamp() throws {
    try GatedBuildHarness.run { setup in
      let status = Toolchain.build(GatedBuildHarness.compileRequest())
      #expect(status == 0)
      #expect(FileManager.default.fileExists(atPath: setup.xcodebuildMarker))
    }
  }

  @Test
  static func swiftPackageBuildRunsWithoutABuildStamp() throws {
    try GatedBuildHarness.run { setup in
      let bin = setup.root + "/fakebin/"
      try FileManager.default.createSymbolicLink(
        atPath: bin + "swift", withDestinationPath: bin + "xcodebuild")
      #expect(SwiftPM.build(.init()) == 0)
      let arguments = try String(contentsOfFile: setup.xcodebuildArgumentsLog, encoding: .utf8)
      #expect(arguments.split(separator: "\n").contains("build"))
    }
  }
}
