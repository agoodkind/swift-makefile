//
//  MakeMaintenanceTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - MakeMaintenanceTests

enum MakeMaintenanceTests {
  private static var manager: FileManager { .default }

  @Test
  static func runsProjectCleanAfterAllSharedDirectoriesAreGone() throws {
    let root = try makeDirectory()
    defer { removeTemporary(root.path) }
    let paths = [".build", ".make/.build", "My App/Derived Data"]
    let directories = paths.map { root.appendingPathComponent($0) }
    for directory in directories {
      try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try Data().write(to: root.appendingPathComponent("Package.swift"))
    var packageRan = false
    let status = MakeMaintenance.clean(
      in: root,
      derivedData: "My App/Derived Data",
      command: "project clean",
      cleanPackage: {
        packageRan = true
        #expect(manager.fileExists(atPath: directories[0].path))
        return 0
      },
      runCommand: { command in
        #expect(packageRan)
        #expect(command == "project clean")
        #expect(directories.allSatisfy { !manager.fileExists(atPath: $0.path) })
        return 23
      })
    #expect(status == 23)
  }

  @Test
  static func refusesUnsafeCleanPathsBeforeCallingTheProject() throws {
    let base = try makeDirectory()
    defer { removeTemporary(base.path) }
    let root = base.appendingPathComponent("project", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)
    let externalBuild = outside.appendingPathComponent("build")
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    try manager.createDirectory(at: externalBuild, withIntermediateDirectories: true)
    try manager.createSymbolicLink(
      at: root.appendingPathComponent("linked"), withDestinationURL: outside)
    let file = root.appendingPathComponent("source.swift")
    try Data().write(to: file)
    for path in [root.path, externalBuild.path, "../outside", "linked/build", file.path] {
      let status = MakeMaintenance.clean(
        in: root,
        derivedData: path,
        command: "project clean",
        cleanPackage: { 0 },
        runCommand: { _ in
          Issue.record("The project cleanup ran with an unsafe path.")
          return 0
        })
      #expect(status != 0)
      #expect(manager.fileExists(atPath: externalBuild.path))
      #expect(manager.fileExists(atPath: file.path))
    }
  }

  @Test
  static func writesAReadableHeaderWithTheGitIdentity() throws {
    let root = try makeDirectory()
    defer { removeTemporary(root.path) }
    let identity = GitIdentity(name: "Author & Co", email: "test@example.org")
    try MakeMaintenance.writeHeader(identity: identity, in: root)
    let file = root.appendingPathComponent("IDETemplateMacros.plist")
    let macros = try PropertyListDecoder().decode(
      [String: String].self, from: Data(contentsOf: file))
    let header = try #require(macros["FILEHEADER"])
    #expect(header.contains("Created by Author & Co <test@example.org> on ___DATE___"))
  }

  @Test
  static func installsTheExecutableHookOnceAndPreservesExistingHooks() throws {
    let root = try makeDirectory()
    defer { removeTemporary(root.path) }
    let environment = [
      "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_COUNT": "0",
    ]
    let initialized = Shell.run("git", ["init", root.path], environment: environment)
    try #require(initialized.status == 0, "\(initialized)")
    let directory = root.appendingPathComponent(".git/hooks", isDirectory: true)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let link = directory.appendingPathComponent("pre-commit")
    let destination = root.appendingPathComponent("hook source", isDirectory: true)
    let canonical = destination.appendingPathComponent("pre-commit")
    let previous = Data("previous hook".utf8)
    try previous.write(to: link)
    for _ in 0..<2 {
      let status = try MakeMaintenance.installHooks(
        in: root, destination: destination, environment: environment)
      try #require(status == 0)
    }
    #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == canonical.path)
    #expect(manager.isExecutableFile(atPath: link.path))
    let backups = try manager.contentsOfDirectory(atPath: directory.path)
      .filter { $0.hasPrefix("pre-commit.backup.") }
    try #require(backups.count == 1)
    #expect(try Data(contentsOf: directory.appendingPathComponent(backups[0])) == previous)

    let external = root.appendingPathComponent("global hooks")
    var overridden = environment
    overridden["GIT_CONFIG_COUNT"] = "1"
    overridden["GIT_CONFIG_KEY_0"] = "core.hooksPath"
    overridden["GIT_CONFIG_VALUE_0"] = external.path
    let refused = try MakeMaintenance.installHooks(
      in: root, destination: destination, environment: overridden)
    #expect(refused != 0)
    #expect(!manager.fileExists(atPath: external.path))
  }

  @Test
  static func smokeFetchRefusesOfflineModeAndProtectsTheInstalledEngine() throws {
    let root = try makeDirectory()
    defer { removeTemporary(root.path) }
    let installed = root.appendingPathComponent(".make")
    try manager.createDirectory(at: installed, withIntermediateDirectories: true)
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/smoke-bootstrap.sh")
    try manager.copyItem(at: script, to: installed.appendingPathComponent("swift-mk-bootstrap.sh"))
    let binary = installed.appendingPathComponent("swift-mk")
    let rules = installed.appendingPathComponent("swift.mk")
    let original = Data("existing installation".utf8)
    try original.write(to: binary)
    try original.write(to: rules)
    let probe = root.appendingPathComponent("probe")
    var environment = [
      "PATH": "/usr/bin:/bin", "SWIFT_MK_BIN": binary.path, "SWIFT_MK_DEV_DIR": root.path,
      "PROBE_DIRECTORY": probe.path, "_SWIFT_MK_PROVISIONED": "1",
    ]
    #expect(try MakeMaintenance.smokeFetch(in: root, environment: environment) == 1)
    #expect(!manager.fileExists(atPath: probe.path))
    environment.removeValue(forKey: "_SWIFT_MK_PROVISIONED")
    #expect(try MakeMaintenance.smokeFetch(in: root, environment: environment) == 0)
    let temporary = try String(contentsOf: probe, encoding: .utf8)
      .trimmingCharacters(in: .newlines)
    #expect(!manager.fileExists(atPath: temporary))
    #expect(try Data(contentsOf: binary) == original)
    #expect(try Data(contentsOf: rules) == original)
  }

  private static func makeDirectory() throws -> URL {
    let root = manager.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    return root.resolvingSymlinksInPath()
  }
}
