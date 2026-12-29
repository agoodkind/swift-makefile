//
//  BootstrapTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - BootstrapTests

final class BootstrapTests {
  static var engine: URL {
    Bundle(for: BootstrapTests.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("swift-mk")
  }

  @Test
  static func offlineHelpNeverContactsTheServer() async throws {
    try await BootstrapHelperRunner.withConsumer { consumer in
      let offline = ["_SWIFT_MK_PROVISIONED": "1"]
      let script = consumer.file(".make/" + BootstrapHelperRunner.script)
      let binary = consumer.file(".make/swift-mk")
      try consumer.writeScript()
      try FileManager.default.createSymbolicLink(at: binary, withDestinationURL: engine)
      let ready = try await consumer.help(offline)
      try #require(ready.status == 0, "\(ready)")
      #expect(ready.output.contains("make build"))
      #expect(consumer.server.requests().isEmpty)

      try FileManager.default.removeItem(at: binary)
      let missing = try await consumer.help(offline)
      #expect(missing.status != 0)
      #expect(missing.output.contains(".make/swift-mk"), "\(missing)")

      try BootstrapHelperRunner.install(
        BootstrapHelperRunner.repository.appendingPathComponent(
          "Tests/SwiftMkCoreTests/Fixtures/bootstrap-engine.sh"), at: binary)
      let failed = try await consumer.help(["_SWIFT_MK_PROVISIONED": "1", "FAIL_LAUNCH": "1"])
      #expect(failed.status != 0)
      #expect(failed.output.contains("37"), "\(failed)")
      #expect(failed.output.contains("could not start"), "\(failed)")
      #expect(failed.output.contains(".make/swift-mk"), "\(failed)")

      try Data().write(to: script)
      let empty = try await consumer.help(offline)
      #expect(empty.status != 0)
      #expect(empty.output.contains(BootstrapHelperRunner.script), "\(empty)")
      try FileManager.default.removeItem(at: script)
      let absent = try await consumer.help(offline)
      #expect(absent.status != 0)
      #expect(absent.output.contains(BootstrapHelperRunner.script), "\(absent)")
      #expect(consumer.server.requests().isEmpty)
    }
  }

  @Test
  static func explicitBinaryDoesNotDownloadARelease() async throws {
    try await BootstrapHelperRunner.withConsumer { consumer in
      try consumer.writeScript()
      let custom = consumer.file("custom engine")
      try FileManager.default.createSymbolicLink(at: custom, withDestinationURL: engine)
      let offline = try await consumer.help([
        "SWIFT_MK_BIN": custom.path, "_SWIFT_MK_PROVISIONED": "1",
      ])
      #expect(offline.status == 0, "\(offline)")
      #expect(offline.output.contains("make build"))
      #expect(!FileManager.default.fileExists(atPath: consumer.file(".make/swift-mk").path))
      let result = try await consumer.help(["SWIFT_MK_BIN": engine.path])
      #expect(result.status == 0, "\(result)")
      #expect(result.output.contains("make build"))
      #expect(consumer.server.requests().isEmpty)
    }
  }
}
