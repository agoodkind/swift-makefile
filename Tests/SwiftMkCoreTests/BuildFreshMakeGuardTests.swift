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

  private static func withGuardConsumer(_ body: (GuardConsumer) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swift-mk-fresh-guard-\(UUID().uuidString)", isDirectory: true)
    defer { removeTemporary(directory.path) }
    try body(try GuardConsumer(directory: directory))
  }
}

// MARK: - GuardConsumer

private let inputTime = Date(timeIntervalSince1970: 946_684_800)
private let recordTime = inputTime.addingTimeInterval(3_600)

private struct GuardConsumer {
  let product: URL

  private let root: URL
  private let engineLogFile: URL
  private let recordFile: URL

  init(directory: URL) throws {
    root = directory.appendingPathComponent("consumer", isDirectory: true)
    engineLogFile = directory.appendingPathComponent("engine.log")
    recordFile = root.appendingPathComponent(".make/.build/last-success")
    product = root.appendingPathComponent(".build/product")

    let manager = FileManager.default
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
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

  func buildAndSettle(_ variables: [String]) throws {
    let result = runMake(variables)
    try #require(result.status == 0, "initial make build failed: \(result.combined)")
    try #require(try engineLog().contains("engine:build "))
    try settleTimes()
  }

  func settleTimes() throws {
    let manager = FileManager.default
    var paths = [root.path]
    for relative in manager.subpaths(atPath: root.path) ?? [] {
      paths.append(root.appendingPathComponent(relative).path)
    }
    for path in paths {
      try manager.setAttributes([.modificationDate: inputTime], ofItemAtPath: path)
    }
    try manager.setAttributes([.modificationDate: recordTime], ofItemAtPath: recordFile.path)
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
