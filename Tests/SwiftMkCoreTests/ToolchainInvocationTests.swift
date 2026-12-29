//
//  ToolchainInvocationTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ToolchainInvocationTests

@Suite(.serialized)
enum ToolchainInvocationTests {
  @Test
  static func productBuildPreservesCacheOptionsWhenAddingVersions() throws {
    try ToolchainHarness.run { setup in
      let flag = "SWIFT_ENABLE_PREFIX_MAPPING=YES"
      let request = Toolchain.Request(
        generator: .xcodegen,
        scheme: "App",
        project: "App.xcodeproj",
        cacheArguments: [flag])
      try #require(Toolchain.build(request) == 0)
      let log = try String(contentsOfFile: setup.xcodebuildArgumentsLog, encoding: .utf8)
      let arguments = log.split(separator: "\n")
      #expect(arguments.contains { $0.hasPrefix("MARKETING_VERSION=") })
      #expect(arguments.contains { $0.hasPrefix("CURRENT_PROJECT_VERSION=") })
      #expect(arguments.contains(Substring(flag)))
    }
  }

  @Test
  static func swiftPackageBuildInvokesTheBuildCommand() throws {
    try ToolchainHarness.run { setup in
      let bin = setup.root + "/fakebin/"
      try FileManager.default.createSymbolicLink(
        atPath: bin + "swift", withDestinationPath: bin + "xcodebuild")
      #expect(SwiftPM.build(.init()) == 0)
      let arguments = try String(contentsOfFile: setup.xcodebuildArgumentsLog, encoding: .utf8)
      #expect(arguments.split(separator: "\n").contains("build"))
    }
  }
}
