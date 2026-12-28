//
//  ScaffoldTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ScaffoldTests

enum ScaffoldTests {
  @Test(arguments: [
    Scaffold.Kind.swiftpm, .tuist, .xcodegen, .xcode,
  ])
  static func initializesAProjectAndRepeatsWithoutWriting(_ kind: Scaffold.Kind) throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    try project.create(kind)
    #expect(Scaffold.projectKind(in: project.root) == kind)
    let preview = try Scaffold.run(in: project.root, dryRun: true)
    #expect(!project.exists("Makefile"))
    #expect(!project.exists(".github"))
    let changes = try Scaffold.run(in: project.root)
    #expect(changes == preview)
    #expect(changes.count == 7)
    let makefile = try project.read("Makefile")
    #expect(makefile.contains("include bootstrap.mk"))
    if kind != .swiftpm {
      #expect(makefile.contains("SWIFT_XCODE_GENERATOR := \(kind.rawValue)"))
      #expect(makefile.contains("SWIFT_XCODE_SCHEME := Example"))
    }
    #expect(try Scaffold.run(in: project.root).isEmpty)
  }

  @Test
  static func repairsSharedFilesWithoutDiscardingCustomizations() throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    try project.create(.swiftpm)
    _ = try Scaffold.run(in: project.root)
    let bootstrap = try project.read("bootstrap.mk")
    let original = try project.read("Makefile") + "\nCONFIG := Release\n"
    try project.write("Makefile", original)
    try project.write("bootstrap.mk", "")
    try project.write(".gitignore", "Other/\n")
    let instructions = try project.read("AGENTS.md")
    let damaged = instructions.replacingOccurrences(of: "make build", with: "stale instruction")
    try project.write("AGENTS.md", "Before\n" + damaged + "After\n")
    let caller = ".github/workflows/ci.yml"
    let workflow = try project.read(caller)
    let changed = workflow.replacingOccurrences(of: "  id-token: write\n", with: "")
    try project.write(caller, changed + "# Preserve this comment.\n")
    _ = try Scaffold.run(in: project.root)
    #expect(try project.read("Makefile") == original)
    #expect(try project.read("bootstrap.mk") == bootstrap)
    #expect(try project.read("AGENTS.md") == "Before\n" + instructions + "After\n")
    #expect(try project.read(".gitignore").contains("Other/\n/.make/"))
    let repaired = try project.read(caller)
    #expect(repaired.contains("  id-token: write\n"))
    #expect(repaired.hasSuffix("# Preserve this comment.\n"))
    #expect(try Scaffold.run(in: project.root).isEmpty)
  }

  @Test
  static func repairsIndentedPermissionsWithoutDuplicateKeys() throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    try project.create(.swiftpm)
    _ = try Scaffold.run(in: project.root)
    let path = ".github/workflows/ci.yml"
    let original = try project.read(path)
    let fourSpaces = """
      permissions:
          contents: read
          actions: write
          id-token: read # needed for verification

      """
    let start = try #require(original.range(of: "permissions:\n"))
    let end = try #require(original.range(of: "\njobs:"))
    try project.write(
      path, original.replacingCharacters(in: start.lowerBound..<end.lowerBound, with: fourSpaces))
    _ = try Scaffold.run(in: project.root)
    let fixed = try project.read(path)
    #expect(fixed.components(separatedBy: "id-token:").count == 2)
    #expect(fixed.contains("\n    id-token: write # needed for verification"))
    #expect(fixed.contains("\n    statuses: write\n"))
    #expect(try Scaffold.run(in: project.root).isEmpty)
  }

  @Test
  static func nestedProjectKeepsBothWorkflowsAtTheRepositoryRoot() throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    try project.write(".git", "gitdir: ../metadata\n")
    try project.write("safari/Package.swift", "")
    let nested = project.root.appendingPathComponent("safari")
    _ = try Scaffold.run(in: nested)
    #expect(!project.exists("safari/.github"))
    #expect(project.exists("safari/Makefile"))
    for name in ["ci.yml", "release.yml"] {
      let workflow = try project.read(".github/workflows/" + name)
      #expect(workflow.contains("-C safari"))
    }
  }

  @Test
  static func refusesAnUnknownProjectWithoutWriting() throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    #expect(Scaffold.projectKind(in: project.root) == nil)
    #expect(throws: (any Error).self) { try Scaffold.run(in: project.root) }
    #expect(!project.exists("Makefile"))
  }

  private struct Fixture {
    let root: URL

    init() throws {
      root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "swift-mk scaffold " + UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func create(_ kind: Scaffold.Kind) throws {
      switch kind {
      case .swiftpm:
        try write("Package.swift", "")
      case .tuist:
        try write("Project.swift", "let project = Project(name: \"Example\")")
      case .xcodegen:
        try write("project.yml", "name: Example\n")
      case .xcode:
        try write("Example.xcodeproj/project.pbxproj", "")
      }
    }

    func read(_ path: String) throws -> String {
      try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
      FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    func write(_ path: String, _ text: String) throws {
      let file = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try text.write(to: file, atomically: true, encoding: .utf8)
    }
  }
}
