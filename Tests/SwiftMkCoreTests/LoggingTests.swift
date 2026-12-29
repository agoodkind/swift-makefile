//
//  LoggingTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-09.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - LoggingTests

extension EnvironmentSerialized {
  @Suite enum LoggingTests {
    @Test
    static func writesDiagnosticsUnderTheConfiguredRoot() throws {
      try TestGlobalLock.withLock {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
          "swift-mk-logging-\(UUID().uuidString)", isDirectory: true)
        let saved = Environment.snapshot(["SWIFT_MK_ROOT"])
        defer {
          saved.restore()
          removeTemporary(root.path)
        }
        setenv("SWIFT_MK_ROOT", root.path, 1)

        Logging.record("fixture: started", level: "info")
        Logging.record("fixture: stopped", level: "error")

        let file = root.appendingPathComponent(".make/logs/fixture.jsonl")
        let text = try String(contentsOf: file, encoding: .utf8)
        let records = try text.split(separator: "\n").map { line in
          try JSONDecoder().decode([String: String].self, from: Data(line.utf8))
        }
        #expect(records.map { $0["msg"] } == ["fixture: started", "fixture: stopped"])
        #expect(records.map { $0["level"] } == ["info", "error"])
      }
    }
  }
}
