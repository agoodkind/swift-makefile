//
//  ScriptTestSupport.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

// MARK: - ScriptTestSupport

enum ScriptTestSupport {
  static func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  static func fixtureURL(_ name: String) -> URL {
    repoRoot().appendingPathComponent("Tests/SwiftMkCoreTests/Fixtures/\(name)")
  }

  static func withTemporaryDirectory(
    prefix: String = "swift-mk-script-test",
    _ run: (URL) throws -> Void
  ) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "\(prefix)-\(UUID().uuidString)",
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
