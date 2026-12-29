//
//  ThinMakefileTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ThinMakefileTests

enum ThinMakefileTests {
  @Test
  static func replayKeepsTextSettingsAroundANonTextEnvironmentEntry() {
    let raw = Data("MODE=test\0BINARY=".utf8) + Data([0xFF]) + Data("\0PATH=/bin\0".utf8)
    #expect(RecipeContract.environmentVariables(raw) == ["MODE=test", "PATH=/bin"])
  }

  @Test(arguments: ["Sources/File.swift", "App Sources/My File.swift"])
  static func rebuildsOnlyAfterChanges(_ source: String) throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    try project.write(source)
    try project.make(["help"])
    #expect(!project.exists("scans"))
    try project.build(1)
    try project.build(1)
    try project.write(source, text: "let updated = true")
    try project.build(2)
    try project.write("Library.swift")
    try project.build(3)
    try project.delete(source)
    try project.build(4)
    try project.delete("App Product")
    try project.build(5)
    try project.build(6, ["MODE=release"])
    try project.build(6, ["MODE=release"])
    try project.build(7, ["MODE=release", "FORCE=1"])
  }

  @Test
  static func rebuildsForConfigurationAndNativeSourcesWithAnExplicitMakefile() throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    let paths = [
      "Config/Debug.xcconfig", "Resources/Info.plist", "project.yml", "Tuist/Deep/Inputs/data",
      "Code/Cost$1.cpp", "Code/Bridge.mm", "Code/Type.hpp",
    ]
    for path in paths { try project.write(path) }
    let makefile = project.root.appendingPathComponent("Project Rules")
    try FileManager.default.moveItem(
      at: project.root.appendingPathComponent("Makefile"), to: makefile)
    let options = ["-f", makefile.path]
    try project.build(1, options)
    try project.build(1, options)
    let stamp = project.root.appendingPathComponent(".make/build/test/stamp")
    for (index, name) in (paths + [makefile.lastPathComponent]).enumerated() {
      let file = project.root.appendingPathComponent(name)
      let handle = try FileHandle(forWritingTo: file)
      try handle.seekToEnd()
      try handle.write(contentsOf: Data("\n".utf8))
      try handle.close()
      let previous = try FileManager.default.attributesOfItem(atPath: stamp.path)
      let date = try #require(previous[.modificationDate] as? Date)
      try FileManager.default.setAttributes(
        [.modificationDate: date.addingTimeInterval(2)], ofItemAtPath: file.path)
      try project.build(index + 2, options)
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
  }

  @Test
  static func failedBuildDoesNotUpdateStamp() throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    let failure = try project.invoke("/usr/bin/make", ["build", "FAIL_BUILD=1"])
    #expect(failure.status != 0)
    #expect(failure.output.contains("fixture compiler failed"))
    #expect(!project.exists(".make/build/test/stamp"))
    try project.build(1)
  }

  @Test(arguments: ["build", "lint"], [0, 1])
  static func rejectsOverridesBeforeRunningRecipes(_ target: String, before: Int) throws {
    let project = try Fixture()
    defer { removeTemporary(project.root.path) }
    let result = try project.invoke(
      "/usr/bin/make", ["custom", "help", "REPLACEMENT=\(target)", "BEFORE=\(before)"])
    #expect(result.status != 0)
    #expect(result.output.contains("Makefile:"), "\(result)")
    #expect(result.output.contains("shared recipe for \(target)"), "\(result)")
    #expect(result.output.contains("separate target"), "\(result)")
    #expect(!project.exists("custom-ran"))
    #expect(!project.exists("replaced"))
    try project.make(["custom"])
    #expect(project.exists("custom-ran"))
  }

  private final class Fixture {
    let root: URL
    let engine: String

    init() throws {
      let manager = FileManager.default
      root = manager.temporaryDirectory.appendingPathComponent("Make Test " + UUID().uuidString)
      engine =
        Bundle(for: Fixture.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("swift-mk").path
      try manager.createDirectory(at: root, withIntermediateDirectories: true)
      let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
      let wrapper = root.appendingPathComponent("engine")
      try manager.copyItem(at: fixtures.appendingPathComponent("stamp-engine.sh"), to: wrapper)
      try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
      try manager.copyItem(
        at: fixtures.appendingPathComponent("stamp.mk"), to: root.appendingPathComponent("Makefile")
      )
      let initialized = try invoke("/usr/bin/git", ["init"])
      try #require(initialized.status == 0, "\(initialized)")
      let provision = try invoke(engine, ["provision-bundle"])
      try #require(provision.status == 0, "\(provision)")
      #expect(exists(".make/swiftlint.yml"))
    }

    func write(_ path: String, text: String = "let value = 1") throws {
      let file = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
      FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    func delete(_ path: String) throws {
      try FileManager.default.removeItem(at: root.appendingPathComponent(path))
    }

    func build(_ expected: Int, _ options: [String] = []) throws {
      try make(["build"] + options)
      let builds = try String(contentsOf: root.appendingPathComponent("builds"), encoding: .utf8)
      #expect(builds.split(separator: "\n").count == expected)
    }

    func make(_ arguments: [String]) throws {
      let result = try invoke("/usr/bin/make", arguments)
      try #require(result.status == 0, "\(result)")
    }

    func invoke(_ executable: String, _ arguments: [String]) throws -> MakeResult {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: executable)
      process.currentDirectoryURL = root
      process.arguments = arguments
      process.environment = [
        "PATH": "/usr/bin:/bin", "GITHUB_ACTIONS": "true", "GITHUB_RUN_ID": "1", "ENGINE": engine,
      ]
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return MakeResult(
        output: Output.decodeCapturedUTF8(output), status: process.terminationStatus)
    }
  }
}
