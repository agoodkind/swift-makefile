//
//  StartCasProxyScriptTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - StartCasProxyScriptTests

enum StartCasProxyScriptTests {
  @Test
  static func poolModeDiscoversGatewayStartsProxyAndExportsSocket() throws {
    try withTemporaryDirectory { directory in
      let fileManager = FileManager.default
      let poolCache = directory.appendingPathComponent("pool-cache", isDirectory: true)
      let poolBin = poolCache.appendingPathComponent("bin", isDirectory: true)
      let fakePathDir = directory.appendingPathComponent("fake-path", isDirectory: true)
      let runnerTemp = directory.appendingPathComponent("runner-temp", isDirectory: true)
      let githubEnv = directory.appendingPathComponent("github-env")
      let argsLog = directory.appendingPathComponent("broker-args.log")
      let socketPath = directory.appendingPathComponent("proxy.sock").path
      try fileManager.createDirectory(at: poolBin, withIntermediateDirectories: true)
      try fileManager.createDirectory(at: fakePathDir, withIntermediateDirectories: true)
      try fileManager.createDirectory(at: runnerTemp, withIntermediateDirectories: true)
      fileManager.createFile(atPath: githubEnv.path, contents: Data())

      let brokerTarget = poolBin.appendingPathComponent("gha-mac-broker")
      try fileManager.copyItem(at: fixtureURL("fake-cas-broker.sh"), to: brokerTarget)
      try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brokerTarget.path)

      let routeTarget = fakePathDir.appendingPathComponent("route")
      try fileManager.copyItem(at: fixtureURL("fake-route.sh"), to: routeTarget)
      try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: routeTarget.path)

      let existingPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
      let result = Shell.run(
        "/bin/bash",
        [startCasProxyScript().path],
        environment: [
          "PATH": "\(fakePathDir.path):\(existingPath)",
          "GITHUB_ENV": githubEnv.path,
          "RUNNER_TEMP": runnerTemp.path,
          "SWIFT_MK_POOL": "1",
          "SWIFT_MK_POOL_CACHE_ROOT": poolCache.path,
          "SWIFT_MK_CAS_SOCKET_PATH": socketPath,
          "CAPACITY_TOKEN": "pool-secret-token",
          "FAKE_ROUTE_GATEWAY": "gateway.test",
          "FAKE_BROKER_ARGS_LOG": argsLog.path,
        ])

      #expect(result.status == 0, "stderr: \(result.stderr)")
      let exported = try String(contentsOf: githubEnv, encoding: .utf8)
      #expect(exported.contains("SWIFT_MK_CAS_REMOTE_SERVICE_PATH=\(socketPath)"))
      let recordedArgs = try String(contentsOf: argsLog, encoding: .utf8)
      #expect(recordedArgs.contains("upstream=http://gateway.test:8081"))
      #expect(recordedArgs.contains("token=pool-secret-token"))
    }
  }

  @Test
  static func skipsGracefullyOnForkPullRequestAndMissingPoolBinary() throws {
    try withTemporaryDirectory { directory in
      let githubEnv = directory.appendingPathComponent("github-env")
      let runnerTemp = directory.appendingPathComponent("runner-temp", isDirectory: true)
      try FileManager.default.createDirectory(at: runnerTemp, withIntermediateDirectories: true)
      FileManager.default.createFile(atPath: githubEnv.path, contents: Data())

      let forkResult = Shell.run(
        "/bin/bash",
        [startCasProxyScript().path],
        environment: [
          "GITHUB_ENV": githubEnv.path,
          "RUNNER_TEMP": runnerTemp.path,
          "IS_FORK_PR": "true",
          "SWIFT_MK_POOL": "1",
          "SWIFT_MK_POOL_CACHE_ROOT": directory.path,
        ])
      #expect(forkResult.status == 0)

      let missingBinaryResult = Shell.run(
        "/bin/bash",
        [startCasProxyScript().path],
        environment: [
          "GITHUB_ENV": githubEnv.path,
          "RUNNER_TEMP": runnerTemp.path,
          "SWIFT_MK_POOL": "1",
          "SWIFT_MK_POOL_CACHE_ROOT": directory.path,
        ])
      #expect(missingBinaryResult.status == 0)

      let exported = try String(contentsOf: githubEnv, encoding: .utf8)
      #expect(exported.isEmpty)
    }
  }

  private static func startCasProxyScript() -> URL {
    repoRoot().appendingPathComponent(".github/actions/setup-build-env/start-cas-proxy.sh")
  }

  private static func fixtureURL(_ name: String) -> URL {
    repoRoot().appendingPathComponent("Tests/SwiftMkCoreTests/Fixtures/\(name)")
  }

  private static func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private static func withTemporaryDirectory(_ run: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swift-mk-cas-proxy-test-\(UUID().uuidString)",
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
