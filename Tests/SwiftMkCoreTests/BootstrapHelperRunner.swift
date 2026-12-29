//
//  BootstrapHelperRunner.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - MakeResult

struct MakeResult: Sendable {
  let output: String
  let status: Int32
}

// MARK: - BootstrapHelperRunner

struct BootstrapHelperRunner: Sendable {
  static let script = "swift-mk-bootstrap.sh"
  static let raw = "/scripts/" + script
  static let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  static func repositoryRoot() -> String {
    repository.path
  }

  let directory: URL
  let server: FetchServer
  let environment: [String: String]

  static func withConsumer(
    linux: Bool = false,
    _ body: (BootstrapHelperRunner) async throws -> Void
  ) async throws {
    try await FetchServer.withServer(files: [:]) { server in
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("swift-mk consumer " + UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { removeIfPresent(directory.path) }
      let consumer = try BootstrapHelperRunner(directory: directory, server: server, linux: linux)
      try await body(consumer)
    }
  }

  private init(directory: URL, server: FetchServer, linux: Bool) throws {
    self.directory = directory
    self.server = server
    let tools = directory.appendingPathComponent("tools", isDirectory: true)
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    let fixtures = Self.repository.appendingPathComponent("Tests/SwiftMkCoreTests/Fixtures")
    let commands = linux ? ["uname"] : ["codesign", "xcrun"]
    for name in commands {
      try Self.install(
        fixtures.appendingPathComponent("bootstrap-tools.sh"),
        at: tools.appendingPathComponent(name))
    }
    try FileManager.default.copyItem(
      at: Self.repository.appendingPathComponent("bootstrap.mk"),
      to: directory.appendingPathComponent("Makefile"))
    let script = try Data(
      contentsOf: Self.repository.appendingPathComponent("scripts/" + Self.script))
    server.setRoute(Self.raw, FetchRoute(status: 200, headers: [:], body: Array(script)))
    let inherited = TestGlobalLock.withLock { ProcessInfo.processInfo.environment }
    let path = try #require(inherited["PATH"])
    let home = try #require(inherited["HOME"])
    environment = [
      "HOME": home,
      "PATH": tools.path + ":/usr/bin:/bin:/usr/sbin:/sbin:" + path,
      "SWIFT_MK_BASE_URL": server.codeloadBase,
      "SWIFT_MK_RELEASE_BASE": server.codeloadBase,
      "SWIFT_MK_CODELOAD_BASE": server.codeloadBase,
      "GITHUB_ACTIONS": "true",
      "GITHUB_RUN_ID": "1",
      "FIXTURE_TEAM": "H3BMXM4W7H",
      "VERIFICATION_LOG": directory.appendingPathComponent("verified").path,
    ]
  }

  static func install(_ source: URL, at destination: URL) throws {
    let manager = FileManager.default
    try manager.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try manager.copyItem(at: source, to: destination)
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
  }

  func file(_ relative: String) -> URL {
    directory.appendingPathComponent(relative)
  }

  func writeScript() throws {
    try Self.install(
      Self.repository.appendingPathComponent("scripts/" + Self.script),
      at: file(".make/" + Self.script))
  }

  func run(
    _ executable: String,
    _ arguments: [String],
    extra: [String: String] = [:]
  ) async throws -> MakeResult {
    try await OffPoolWork.run {
      let process = Process()
      process.currentDirectoryURL = directory
      process.executableURL = URL(fileURLWithPath: executable)
      process.arguments = arguments
      process.environment = environment.merging(extra) { _, value in value }
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = Output.decodeCapturedUTF8(pipe.fileHandleForReading.readDataToEndOfFile())
      process.waitUntilExit()
      let result = MakeResult(output: output, status: process.terminationStatus)
      if result.status != 0 {
        Output.error("test: \(executable) exited \(result.status): \(output)")
      }
      return result
    }
  }

  func resolve(_ extra: [String: String] = [:]) async throws -> MakeResult {
    try await run("/bin/bash", [".make/" + Self.script], extra: extra)
  }

  func help(_ extra: [String: String] = [:]) async throws -> MakeResult {
    try await run("/usr/bin/make", ["help"], extra: extra)
  }
}
