//
//  ToolchainHarness.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation

@testable import SwiftMkCore

// MARK: - Test cleanup

func removeTemporary(_ path: String) {
  do {
    try FileManager.default.removeItem(atPath: path)
  } catch {
    Output.error("test: could not remove \(path): \(error)")
  }
}

// MARK: - TestGlobalLock

/// Tests share one lock when they change the process environment or working directory.
enum TestGlobalLock {
  static let lock = NSRecursiveLock()

  static func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}

// MARK: - ToolchainHarness

/// Record the arguments that a build would pass to Xcode or SwiftPM.
enum ToolchainHarness {
  struct Setup {
    let root: String
    let xcodebuildArgumentsLog: String
  }

  static func run(_ body: (Setup) throws -> Void) throws {
    try TestGlobalLock.withLock {
      let manager = FileManager.default
      let directory = manager.temporaryDirectory.appendingPathComponent(
        "swiftmk-tools-" + UUID().uuidString, isDirectory: true)
      let bin = directory.appendingPathComponent("fakebin", isDirectory: true)
      try manager.createDirectory(at: bin, withIntermediateDirectories: true)
      let previous = manager.currentDirectoryPath
      let saved = Environment.snapshot([
        "PATH", "SWIFT_MK_ROOT", "XCODE_XCCONFIG_FILE", "SWIFT_MK_SIGN_TEAM",
        "DEVELOPMENT_TEAM", "SWIFT_MK_XCODEBUILD_ARGS", "FAKE_XCODEBUILD_ARGS_LOG",
        "FAKE_XCODEBUILD_FAIL_SCHEME", "FAKE_XCODEBUILD_FAIL_STATUS",
      ])
      defer {
        saved.restore()
        if !manager.changeCurrentDirectoryPath(previous) {
          Output.error("test: could not restore the working directory \(previous)")
        }
        removeTemporary(directory.path)
      }
      let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/record-toolchain.sh")
      let tool = bin.appendingPathComponent("xcodebuild")
      try manager.copyItem(at: fixture, to: tool)
      try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
      guard manager.changeCurrentDirectoryPath(directory.path) else {
        throw CocoaError(.fileReadNoSuchFile)
      }
      let setup = Setup(root: directory.path, xcodebuildArgumentsLog: directory.path + "/args.log")
      setenv("PATH", bin.path + ":" + Env.get("PATH"), 1)
      setenv("SWIFT_MK_ROOT", setup.root, 1)
      setenv("FAKE_XCODEBUILD_ARGS_LOG", setup.xcodebuildArgumentsLog, 1)
      unsetenv("FAKE_XCODEBUILD_FAIL_SCHEME")
      unsetenv("FAKE_XCODEBUILD_FAIL_STATUS")
      unsetenv("SWIFT_MK_XCODEBUILD_ARGS")
      unsetenv("SWIFT_MK_SIGN_TEAM")
      unsetenv("DEVELOPMENT_TEAM")
      unsetenv("XCODE_XCCONFIG_FILE")
      try body(setup)
    }
  }

  static func compileRequest() -> Toolchain.Request {
    Toolchain.Request(generator: .tuist, scheme: "App", workspace: "App.xcworkspace")
  }
}

// MARK: - Environment snapshot

/// Save and restore a set of environment variables around a test that mutates them.
enum Environment {
  struct Snapshot {
    let values: [String: String?]

    func restore() {
      for (name, value) in values {
        if let value {
          setenv(name, value, 1)
        } else {
          unsetenv(name)
        }
      }
    }
  }

  static func snapshot(_ names: [String]) -> Snapshot {
    var values: [String: String?] = [:]
    for name in names {
      values[name] = ProcessInfo.processInfo.environment[name]
    }
    return Snapshot(values: values)
  }
}
