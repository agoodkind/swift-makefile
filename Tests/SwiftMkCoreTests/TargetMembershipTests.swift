//
//  TargetMembershipTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - TargetMembershipTests

enum TargetMembershipTests {
  @Test
  static func reportsPathsThatDisagreeWithTheirTargets() {
    var targets = TargetMembership.Targets()
    targets.add("Sources/App/View.swift", target: "App", isTest: false)
    targets.add("Sources/App/SpeedTests/SpeedView.swift", target: "App", isTest: false)
    targets.add("Checks/ViewCheck.swift", target: "AppTests", isTest: true)
    targets.add("Tests/AppTests/ViewTests.swift", target: "AppTests", isTest: true)
    // An app file that a test target also compiles is still app code.
    targets.add("Sources/App/Shared.swift", target: "App", isTest: false)
    targets.add("Sources/App/Shared.swift", target: "AppTests", isTest: true)

    let files = LintFileList(
      app: [
        "Sources/App/View.swift", "Checks/ViewCheck.swift", "Sources/App/Shared.swift",
        "Sources/Orphan.swift",
      ],
      tests: [
        "Sources/App/SpeedTests/SpeedView.swift", "Tests/AppTests/ViewTests.swift",
        "Tests/AppTests/Fixtures/Sample.swift",
      ])
    let problems = TargetMembership.compare(
      files: files, appTargets: targets.app, testTargets: targets.tests)

    #expect(
      problems == [
        .testWithAppPath(file: "Checks/ViewCheck.swift", target: "AppTests"),
        .appCodeWithTestPath(file: "Sources/App/SpeedTests/SpeedView.swift", target: "App"),
        .noTarget(file: "Sources/Orphan.swift"),
      ])
  }

  @Test
  static func includesLinkedSourcesInGeneratedLocalPackages() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .resolvingSymlinksInPath()
    let generated = root.appendingPathComponent("Products/Generated")
    try manager.createDirectory(at: generated, withIntermediateDirectories: true)
    defer { removeTemporary(root.path) }
    let file = root.appendingPathComponent("View.swift")
    try Data().write(to: file)
    try manager.createSymbolicLink(
      at: generated.appendingPathComponent("Link.swift"), withDestinationURL: file)

    var targets = TargetMembership.Targets()
    try TargetMembership.readPackages(
      [root.path], root: root.path, targets: &targets, paths: [file.path: "View.swift"]
    ) { package in
      if package == root.path {
        return """
          {"dependencies":[{"type":"fileSystem","path":"\(generated.path)"},
          {"type":"fileSystem","path":"/outside"}],"targets":[]}
          """
      }
      #expect(package == generated.path)
      return """
        {"dependencies":[{"type":"fileSystem","path":"\(root.path)"}],
        "targets":[{"name":"Views","type":"library","path":".","sources":["Link.swift"]}]}
        """
    }
    #expect(targets.app["View.swift"] == ["Views"])
  }
}
