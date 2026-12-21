//
//  BuildFreshMakeGuardTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-19.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - BuildFreshMakeGuardTests

enum BuildFreshMakeGuardTests {
  @Test(arguments: [
    ["CONFIG=Release", "TAG=one"],
    ["CONFIG=Debug", "TAG=two"],
  ])
  static func buildRunsWhenOnlyTheConfigKeyChanges(changedVariables: [String]) throws {
    try withGuardConsumer { consumer in
      try consumer.buildAndSettle(["CONFIG=Debug", "TAG=one"])

      let result = consumer.runMake(changedVariables)

      try #require(result.status == 0, "make build failed: \(result.combined)")
      #expect(try consumer.engineLog().contains("engine:build "))
    }
  }

  @Test
  static func buildRunsWhenADeclaredProductIsMissing() throws {
    try withGuardConsumer { consumer in
      try consumer.buildAndSettle(["CONFIG=Debug", "TAG=one"])
      try FileManager.default.removeItem(at: consumer.product)
      try consumer.settleTimes()

      let result = consumer.runMake(["CONFIG=Debug", "TAG=one"])

      try #require(result.status == 0, "make build failed: \(result.combined)")
      #expect(try consumer.engineLog().contains("build Debug"))
    }
  }

  @Test
  static func unchangedBuildSkipsTheCompileAndWritesNothing() throws {
    try withGuardConsumer { consumer in
      try consumer.buildAndSettle(["CONFIG=Debug", "TAG=one"])
      let before = try consumer.modificationTimes()

      let result = consumer.runMake(["CONFIG=Debug", "TAG=one"])

      try #require(result.status == 0, "make build failed: \(result.combined)")
      #expect(try consumer.engineLog().isEmpty)
      #expect(try consumer.modificationTimes() == before)
    }
  }

  @Test
  static func editInSourceDirectoryWithSpacesInvalidatesFreshness() throws {
    try withGuardConsumer { consumer in
      try consumer.buildAndSettle([])
      try consumer.editSource()
      let result = consumer.runMake([])
      try #require(result.status == 0, "make build failed: \(result.combined)")
      #expect(try consumer.engineLog().contains("engine:build-fresh check"))
    }
  }

  @Test
  static func missingKeyFileRunsTheCheckWithoutABuild() throws {
    try withGuardConsumer { consumer in
      try consumer.buildAndSettle(["CONFIG=Debug", "TAG=one"])
      try consumer.removeKeyFile()

      let result = consumer.runMake(["CONFIG=Debug", "TAG=one"])

      try #require(result.status == 0, "make build failed: \(result.combined)")
      let log = try consumer.engineLog()
      #expect(log.contains("engine:build-fresh check"))
      #expect(!log.contains("engine:build "))
    }
  }

  @Test
  static func returnToABuiltVariantSkipsTheBuild() throws {
    try withGuardConsumer { consumer in
      let debug = ["CONFIG=Debug", "SWIFT_MK_FRESH_VARIANT=Debug"]
      try consumer.build(debug)
      try consumer.build(["CONFIG=Release", "SWIFT_MK_FRESH_VARIANT=Release"])
      try consumer.settleTimes(variants: ["Debug", "Release"])
      try consumer.markMakefileNewerThanRecords()

      let result = consumer.runMake(debug)

      try #require(result.status == 0, "make build failed: \(result.combined)")
      let log = try consumer.engineLog()
      #expect(log.contains("engine:build-fresh check"))
      #expect(!log.contains("engine:build "))
    }
  }

  private static func withGuardConsumer(_ body: (GuardConsumer) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swift-mk-fresh-guard-\(UUID().uuidString)", isDirectory: true)
    defer { removeTemporary(directory.path) }
    try body(try GuardConsumer(directory: directory))
  }
}

// MARK: - GuardConsumer

private struct GuardConsumer {
  private static let inputEpochSeconds: TimeInterval = 946_684_800
  private static let secondsPerHour: TimeInterval = 3_600
  private static let inputTime = Date(timeIntervalSince1970: inputEpochSeconds)
  private static let recordTime = inputTime.addingTimeInterval(secondsPerHour)
  private static let churnTime = recordTime.addingTimeInterval(secondsPerHour)

  let product: URL

  private let root: URL
  private let source: URL
  private let engineLogFile: URL
  private let recordDirectory: URL

  init(directory: URL) throws {
    root = directory.appendingPathComponent("consumer project", isDirectory: true)
    engineLogFile = directory.appendingPathComponent("engine.log")
    recordDirectory = root.appendingPathComponent(".make/.build", isDirectory: true)
    product = root.appendingPathComponent(".build/product")

    let manager = FileManager.default
    source = root.appendingPathComponent("Source Files/Model Value.swift")
    try manager.createDirectory(
      at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "let value = 0".write(to: source, atomically: true, encoding: .utf8)
    let repository = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let fixtures = repository.appendingPathComponent("Tests/SwiftMkCoreTests/Fixtures")
    try manager.copyItem(
      at: fixtures.appendingPathComponent("build-fresh-consumer.mk"),
      to: root.appendingPathComponent("Makefile"))
    try manager.copyItem(
      at: fixtures.appendingPathComponent("build-fresh-engine.sh"),
      to: root.appendingPathComponent("swift-mk"))
    try manager.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("swift-mk").path)
    try manager.copyItem(
      at: repository.appendingPathComponent("swift-build.mk"),
      to: root.appendingPathComponent("swift-build.mk"))
    let scripts = root.appendingPathComponent("scripts", isDirectory: true)
    try manager.createDirectory(at: scripts, withIntermediateDirectories: true)
    for script in ["swift-mk-fresh-inputs.sh", "swift-mk-fresh-key.sh"] {
      try manager.copyItem(
        at: repository.appendingPathComponent("scripts").appendingPathComponent(script),
        to: scripts.appendingPathComponent(script))
    }
  }

  func editSource() throws {
    try "let value = 1".write(to: source, atomically: false, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.modificationDate: Self.churnTime], ofItemAtPath: source.path)
  }

  func runMake(_ variables: [String]) -> Shell.Result {
    if FileManager.default.fileExists(atPath: engineLogFile.path) {
      removeTemporary(engineLogFile.path)
    }
    let environment = [
      "ENGINE_LOG": engineLogFile.path,
      "MAKEFLAGS": "",
      "PATH": ProcessInfo.processInfo.environment["PATH", default: ""],
    ]
    return Shell.run(
      "/usr/bin/make", ["-C", root.path, "build"] + variables, environment: environment)
  }

  func build(_ variables: [String]) throws {
    let result = runMake(variables)
    try #require(result.status == 0, "initial make build failed: \(result.combined)")
    try #require(try engineLog().contains("engine:build "))
  }

  func buildAndSettle(_ variables: [String]) throws {
    try build(variables)
    try settleTimes()
  }

  func settleTimes(variants: [String] = [""]) throws {
    let manager = FileManager.default
    var paths = [root.path]
    for relative in manager.subpaths(atPath: root.path) ?? [] {
      paths.append(root.appendingPathComponent(relative).path)
    }
    for path in paths {
      try manager.setAttributes([.modificationDate: Self.inputTime], ofItemAtPath: path)
    }
    for variant in variants {
      let record = recordDirectory.appendingPathComponent(variant)
        .appendingPathComponent("last-success")
      try manager.setAttributes([.modificationDate: Self.recordTime], ofItemAtPath: record.path)
    }
  }

  func removeKeyFile() throws {
    try FileManager.default.removeItem(at: recordDirectory.appendingPathComponent("config-key"))
  }

  func markMakefileNewerThanRecords() throws {
    try FileManager.default.setAttributes(
      [.modificationDate: Self.churnTime],
      ofItemAtPath: root.appendingPathComponent("Makefile").path
    )
  }

  func modificationTimes() throws -> [String: Date] {
    let manager = FileManager.default
    var times: [String: Date] = [:]
    for relative in manager.subpaths(atPath: root.path) ?? [] {
      let attributes = try manager.attributesOfItem(
        atPath: root.appendingPathComponent(relative).path)
      times[relative] = attributes[.modificationDate] as? Date
    }
    return times
  }

  func engineLog() throws -> String {
    guard FileManager.default.fileExists(atPath: engineLogFile.path) else {
      return ""
    }
    return try String(contentsOf: engineLogFile, encoding: .utf8)
  }
}
