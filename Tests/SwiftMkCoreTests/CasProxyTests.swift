//
//  CasProxyTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - CasProxyTests

enum CasProxyTests {
  @Test
  static func parseGatewayIPExtractsGatewayHostFromRouteOutput() {
    let sampleRoute = """
         route to: default
      destination: default
             mask: default
          gateway: gateway.example.test
        interface: en0
            flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>
      """
    #expect(CasProxy.parseGatewayIP(from: sampleRoute) == "gateway.example.test")
    #expect(CasProxy.parseGatewayIP(from: "interface: en0\n") == nil)
    #expect(CasProxy.parseGatewayIP(from: "gateway:\n") == nil)
  }

  @Test
  static func originURLNormalizesSchemeHostAndPort() {
    #expect(
      CasProxy.originURL(from: "https://broker.example/capacity?repo=owner/name")
        == "https://broker.example")
    #expect(
      CasProxy.originURL(from: "https://broker.example:8443/capacity#section")
        == "https://broker.example:8443")
    #expect(CasProxy.originURL(from: "  http://cas.local:9000/v1  ") == "http://cas.local:9000")
    #expect(CasProxy.originURL(from: "") == nil)
    #expect(CasProxy.originURL(from: "/relative/path") == nil)
    #expect(CasProxy.originURL(from: "https://") == nil)
  }

  @Test
  static func expectedSHA256FindsMatchingAssetDigest() {
    let checksums = """
      AABBCCDDEEFF00112233445566778899  gha-mac-broker_darwin_amd64.tar.gz
      0123456789ABCDEF0123456789ABCDEF  gha-mac-broker_darwin_arm64.tar.gz
      """
    #expect(
      CasProxy.expectedSHA256(
        checksumsText: checksums,
        assetName: "gha-mac-broker_darwin_arm64.tar.gz")
        == "0123456789abcdef0123456789abcdef")
    #expect(
      CasProxy.expectedSHA256(
        checksumsText: checksums,
        assetName: "gha-mac-broker_linux_arm64.tar.gz") == nil)
  }
}

// MARK: - CasProxyTestSupport

private enum CasProxyTestSupport {
  static let httpStatusOK = 200
  static let httpStatusUnavailable = 503
  static let readyPollLimit = 50

  final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    var probeURLs: [URL] = []
    var probeTokens: [String] = []
    var downloadedURLs: [URL] = []
    var launchExecutables: [String] = []
    var launchArguments: [[String]] = []
    var tokenFilePermissions: [Int] = []
    var tokenFileContents: [String] = []
    var terminatedPids: [Int32] = []
    var sleepCalls: [TimeInterval] = []

    func withLock(_ body: (Recorder) -> Void) {
      lock.lock()
      defer { lock.unlock() }
      body(self)
    }
  }

  struct Harness {
    let root: URL
    let githubEnv: URL
    let runnerTemp: URL
    let socketPath: String
  }

  static func withHarness(_ body: (Harness) throws -> Void) throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory.appendingPathComponent(
      "swift-mk-cas-proxy-tests-\(UUID().uuidString)", isDirectory: true)
    let runnerTemp = root.appendingPathComponent("temp", isDirectory: true)
    let githubEnv = root.appendingPathComponent("github-env")
    let socketPath = root.appendingPathComponent("proxy.sock").path
    try fileManager.createDirectory(at: runnerTemp, withIntermediateDirectories: true)
    fileManager.createFile(atPath: githubEnv.path, contents: Data())
    defer {
      let removal = Result { try fileManager.removeItem(at: root) }
      if case .failure(let error) = removal {
        Issue.record("could not remove temp directory \(root.path): \(error)")
      }
    }
    try body(
      Harness(
        root: root,
        githubEnv: githubEnv,
        runnerTemp: runnerTemp,
        socketPath: socketPath))
  }

  static func optionValue(_ flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
      return nil
    }
    return arguments[index + 1]
  }

  static func createExecutableFile(at url: URL) throws {
    let fileManager = FileManager.default
    try fileManager.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    fileManager.createFile(atPath: url.path, contents: Data("#!/bin/sh\n".utf8))
    try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  }

  static func baseDependencies(recorder: Recorder) -> CasProxy.Dependencies {
    CasProxy.Dependencies(
      gatewayIP: { nil },
      probeEndpoint: { url, token in
        recorder.withLock { state in
          state.probeURLs.append(url)
          state.probeTokens.append(token)
        }
        return nil
      },
      downloadFile: { url, _ in
        recorder.withLock { $0.downloadedURLs.append(url) }
        return false
      },
      sha256: { _ in nil },
      extractTarball: { _, _ in false },
      launchProxy: { executable, arguments, _ in
        recorder.withLock { state in
          state.launchExecutables.append(executable)
          state.launchArguments.append(arguments)
        }
        return nil
      },
      isProcessRunning: { _ in false },
      terminateProcess: { pid in
        recorder.withLock { $0.terminatedPids.append(pid) }
      },
      sleep: { seconds in
        recorder.withLock { $0.sleepCalls.append(seconds) }
      },
      architecture: { "arm64" })
  }

  static func stubLaunch(
    pid: Int32,
    recorder: Recorder,
    createReadyFile: Bool = true
  ) -> @Sendable (String, [String], String) -> Int32? {
    { executable, arguments, _ in
      recorder.withLock { state in
        state.launchExecutables.append(executable)
        state.launchArguments.append(arguments)
      }
      recordTokenFile(arguments: arguments, recorder: recorder)
      if createReadyFile, let readyPath = optionValue("-ready-file", in: arguments) {
        FileManager.default.createFile(atPath: readyPath, contents: Data("ready\n".utf8))
      }
      if let socket = optionValue("-socket", in: arguments) {
        FileManager.default.createFile(atPath: socket, contents: Data())
      }
      return pid
    }
  }

  static func stubHostedBrokerInstall(
    expectedDigest: String,
    recorder: Recorder,
    dependencies: inout CasProxy.Dependencies
  ) {
    dependencies.probeEndpoint = { url, token in
      recorder.withLock { state in
        state.probeURLs.append(url)
        state.probeTokens.append(token)
      }
      return httpStatusOK
    }
    dependencies.downloadFile = { url, destination in
      recorder.withLock { $0.downloadedURLs.append(url) }
      if url.lastPathComponent == "checksums.txt" {
        let line = "\(expectedDigest)  gha-mac-broker_darwin_arm64.tar.gz\n"
        return FileManager.default.createFile(atPath: destination.path, contents: Data(line.utf8))
      }
      return FileManager.default.createFile(
        atPath: destination.path, contents: Data("tarball".utf8))
    }
    dependencies.sha256 = { _ in expectedDigest }
    dependencies.extractTarball = { _, destinationDir in
      let extracted = URL(fileURLWithPath: destinationDir).appendingPathComponent("gha-mac-broker")
      let created = Result { try createExecutableFile(at: extracted) }
      if case .success = created {
        return true
      }
      return false
    }
  }

  static func recordTokenFile(arguments: [String], recorder: Recorder) {
    guard let tokenPath = optionValue("-token-file", in: arguments) else {
      return
    }
    let attrsResult = Result { try FileManager.default.attributesOfItem(atPath: tokenPath) }
    if case .success(let attrs) = attrsResult, let perms = attrs[.posixPermissions] as? Int {
      recorder.withLock { $0.tokenFilePermissions.append(perms) }
    }
    let textResult = Result { try String(contentsOfFile: tokenPath, encoding: .utf8) }
    if case .success(let text) = textResult {
      recorder.withLock { $0.tokenFileContents.append(text) }
    }
  }
}

// MARK: - CasProxyModeTests

extension CasProxyTests {
  @Test
  static func returnsOneWhenGithubEnvIsMissing() {
    let recorder = CasProxyTestSupport.Recorder()
    let dependencies = CasProxyTestSupport.baseDependencies(recorder: recorder)
    #expect(CasProxy.run(environment: [:], dependencies: dependencies) == 1)
  }

  @Test
  static func poolModeDiscoversGatewayStartsProxyAndExportsSocket() throws {
    try CasProxyTestSupport.withHarness { harness in
      let poolRoot = harness.root.appendingPathComponent("pool-cache", isDirectory: true)
      let brokerURL = poolRoot.appendingPathComponent("bin/gha-mac-broker")
      try CasProxyTestSupport.createExecutableFile(at: brokerURL)

      let recorder = CasProxyTestSupport.Recorder()
      var dependencies = CasProxyTestSupport.baseDependencies(recorder: recorder)
      dependencies.gatewayIP = { "gateway.example.test" }
      dependencies.isProcessRunning = { _ in true }
      dependencies.launchProxy = CasProxyTestSupport.stubLaunch(pid: 9_001, recorder: recorder)

      let status = CasProxy.run(
        environment: [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "SWIFT_MK_POOL": "1",
          "SWIFT_MK_POOL_CACHE_ROOT": poolRoot.path,
          "SWIFT_MK_CAS_PORT": "9090",
          "SWIFT_MK_CAS_SOCKET_PATH": harness.socketPath,
          "CAPACITY_TOKEN": "pool-secret-token",
        ],
        dependencies: dependencies)

      #expect(status == 0)
      let exported = try String(contentsOf: harness.githubEnv, encoding: .utf8)
      #expect(exported == "SWIFT_MK_CAS_REMOTE_SERVICE_PATH=\(harness.socketPath)\n")
      #expect(recorder.launchExecutables == [brokerURL.path])
      let launchedArgs = try #require(recorder.launchArguments.first)
      #expect(
        CasProxyTestSupport.optionValue("-upstream", in: launchedArgs)
          == "http://gateway.example.test:9090")
      #expect(recorder.tokenFilePermissions == [0o600])
      #expect(recorder.tokenFileContents == ["pool-secret-token\n"])
      let tokenPath = try #require(
        CasProxyTestSupport.optionValue("-token-file", in: launchedArgs))
      #expect(!FileManager.default.fileExists(atPath: tokenPath))
      #expect(recorder.terminatedPids.isEmpty)
    }
  }

  @Test
  static func hostedModeProbesDownloadsVerifiesExtractsAndLaunches() throws {
    try CasProxyTestSupport.withHarness { harness in
      let brokerCacheDir = harness.root.appendingPathComponent("broker-cache", isDirectory: true)
      let recorder = CasProxyTestSupport.Recorder()
      var dependencies = CasProxyTestSupport.baseDependencies(recorder: recorder)
      CasProxyTestSupport.stubHostedBrokerInstall(
        expectedDigest: "deadbeef00112233", recorder: recorder, dependencies: &dependencies)
      dependencies.isProcessRunning = { _ in true }
      dependencies.launchProxy = CasProxyTestSupport.stubLaunch(pid: 9_002, recorder: recorder)

      let status = CasProxy.run(
        environment: [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "LOCAL_POOL_CAPACITY_URL": "https://cas.example.test/capacity?repo=a/b",
          "CAPACITY_TOKEN": "hosted-token",
          "SWIFT_MK_CAS_BROKER_CACHE_DIR": brokerCacheDir.path,
          "SWIFT_MK_BROKER_RELEASE_BASE": "https://releases.example.test/v1",
          "SWIFT_MK_CAS_SOCKET_PATH": harness.socketPath,
        ],
        dependencies: dependencies)

      #expect(status == 0)
      #expect(
        recorder.probeURLs.map(\.absoluteString)
          == [
            "https://cas.example.test/compilation_cache_service.keyvalue.v1.KeyValueDB/GetValue"
          ])
      #expect(recorder.probeTokens == ["hosted-token"])
      #expect(
        recorder.downloadedURLs.map(\.absoluteString) == [
          "https://releases.example.test/v1/checksums.txt",
          "https://releases.example.test/v1/gha-mac-broker_darwin_arm64.tar.gz",
        ])
      let cachedBinary = brokerCacheDir.appendingPathComponent("gha-mac-broker").path
      #expect(FileManager.default.isExecutableFile(atPath: cachedBinary))
      #expect(recorder.launchExecutables == [cachedBinary])
      let exported = try String(contentsOf: harness.githubEnv, encoding: .utf8)
      #expect(exported == "SWIFT_MK_CAS_REMOTE_SERVICE_PATH=\(harness.socketPath)\n")
    }
  }

  @Test
  static func hostedModeReusesCachedBrokerWithoutDownloading() throws {
    try CasProxyTestSupport.withHarness { harness in
      let brokerCacheDir = harness.root.appendingPathComponent("broker-cache", isDirectory: true)
      let cachedBinary = brokerCacheDir.appendingPathComponent("gha-mac-broker")
      try CasProxyTestSupport.createExecutableFile(at: cachedBinary)

      let recorder = CasProxyTestSupport.Recorder()
      var dependencies = CasProxyTestSupport.baseDependencies(recorder: recorder)
      dependencies.probeEndpoint = { _, _ in CasProxyTestSupport.httpStatusOK }
      dependencies.isProcessRunning = { _ in true }
      dependencies.launchProxy = CasProxyTestSupport.stubLaunch(pid: 9_003, recorder: recorder)

      let status = CasProxy.run(
        environment: [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "LOCAL_POOL_CAPACITY_URL": "https://cas.example.test/capacity",
          "CAPACITY_TOKEN": "hosted-token",
          "SWIFT_MK_CAS_BROKER_CACHE_DIR": brokerCacheDir.path,
          "SWIFT_MK_CAS_SOCKET_PATH": harness.socketPath,
        ],
        dependencies: dependencies)

      #expect(status == 0)
      #expect(recorder.downloadedURLs.isEmpty)
      #expect(recorder.launchExecutables == [cachedBinary.path])
    }
  }
}

// MARK: - CasProxySkipAndTimeoutTests

extension CasProxyTests {
  @Test
  static func skipsOnDisabledProfileForkPRMissingBinaryAndNon200Probe() throws {
    try CasProxyTestSupport.withHarness { harness in
      let recorder = CasProxyTestSupport.Recorder()
      var dependencies = CasProxyTestSupport.baseDependencies(recorder: recorder)
      dependencies.probeEndpoint = { _, _ in CasProxyTestSupport.httpStatusUnavailable }
      dependencies.gatewayIP = { "gateway.example.test" }

      let cases: [[String: String]] = [
        [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "CACHE_PROFILE": "off",
          "SWIFT_MK_POOL": "1",
        ],
        [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "IS_FORK_PR": "true",
          "SWIFT_MK_POOL": "1",
        ],
        [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "SWIFT_MK_POOL": "1",
          "SWIFT_MK_POOL_CACHE_ROOT": harness.root.path,
        ],
        [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "LOCAL_POOL_CAPACITY_URL": "https://cas.example.test/capacity",
          "CAPACITY_TOKEN": "hosted-token",
        ],
      ]

      for envCase in cases {
        #expect(CasProxy.run(environment: envCase, dependencies: dependencies) == 0)
      }

      #expect(recorder.launchExecutables.isEmpty)
      let exported = try String(contentsOf: harness.githubEnv, encoding: .utf8)
      #expect(exported.isEmpty)
    }
  }

  @Test
  static func readinessTimeoutTerminatesProcessCleansSocketAndTokenAndExitsZero() throws {
    try CasProxyTestSupport.withHarness { harness in
      let poolRoot = harness.root.appendingPathComponent("pool-cache", isDirectory: true)
      let brokerURL = poolRoot.appendingPathComponent("bin/gha-mac-broker")
      try CasProxyTestSupport.createExecutableFile(at: brokerURL)

      let recorder = CasProxyTestSupport.Recorder()
      var dependencies = CasProxyTestSupport.baseDependencies(recorder: recorder)
      dependencies.gatewayIP = { "gateway.example.test" }
      dependencies.isProcessRunning = { _ in true }
      dependencies.launchProxy = CasProxyTestSupport.stubLaunch(
        pid: 4_242, recorder: recorder, createReadyFile: false)

      let status = CasProxy.run(
        environment: [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "SWIFT_MK_POOL": "1",
          "SWIFT_MK_POOL_CACHE_ROOT": poolRoot.path,
          "SWIFT_MK_CAS_SOCKET_PATH": harness.socketPath,
          "CAPACITY_TOKEN": "timeout-token",
        ],
        dependencies: dependencies)

      #expect(status == 0)
      #expect(recorder.sleepCalls.count == CasProxyTestSupport.readyPollLimit)
      #expect(recorder.terminatedPids == [4_242])
      #expect(!FileManager.default.fileExists(atPath: harness.socketPath))
      let launchedArgs = try #require(recorder.launchArguments.first)
      let tokenPath = try #require(
        CasProxyTestSupport.optionValue("-token-file", in: launchedArgs))
      #expect(!FileManager.default.fileExists(atPath: tokenPath))
      let exported = try String(contentsOf: harness.githubEnv, encoding: .utf8)
      #expect(exported.isEmpty)
    }
  }

  @Test
  static func checksumMismatchSkipsWithoutExtractingOrLaunching() throws {
    try CasProxyTestSupport.withHarness { harness in
      let brokerCacheDir = harness.root.appendingPathComponent("broker-cache", isDirectory: true)
      let recorder = CasProxyTestSupport.Recorder()
      var dependencies = CasProxyTestSupport.baseDependencies(recorder: recorder)
      dependencies.probeEndpoint = { _, _ in CasProxyTestSupport.httpStatusOK }
      dependencies.downloadFile = { url, destination in
        recorder.withLock { $0.downloadedURLs.append(url) }
        if url.lastPathComponent == "checksums.txt" {
          let line = "expecteddigest  gha-mac-broker_darwin_arm64.tar.gz\n"
          return FileManager.default.createFile(
            atPath: destination.path, contents: Data(line.utf8))
        }
        return FileManager.default.createFile(
          atPath: destination.path, contents: Data("bad".utf8))
      }
      dependencies.sha256 = { _ in "actualdifferentdigest" }

      let status = CasProxy.run(
        environment: [
          "GITHUB_ENV": harness.githubEnv.path,
          "RUNNER_TEMP": harness.runnerTemp.path,
          "LOCAL_POOL_CAPACITY_URL": "https://cas.example.test/capacity",
          "CAPACITY_TOKEN": "hosted-token",
          "SWIFT_MK_CAS_BROKER_CACHE_DIR": brokerCacheDir.path,
        ],
        dependencies: dependencies)

      #expect(status == 0)
      #expect(recorder.launchExecutables.isEmpty)
      let exported = try String(contentsOf: harness.githubEnv, encoding: .utf8)
      #expect(exported.isEmpty)
    }
  }

  @Test
  static func resolvedSocketPathIsDeterministicOnGitHubActions() {
    let ciPath = CasProxy.resolvedSocketPath(environment: [
      "GITHUB_ACTIONS": "true",
      "GITHUB_RUN_ID": "123456",
      "GITHUB_RUN_ATTEMPT": "2",
    ])
    #expect(ciPath == "/tmp/swift-mk-cas.sock")

    let explicitPath = CasProxy.resolvedSocketPath(environment: [
      "GITHUB_ACTIONS": "true",
      "SWIFT_MK_CAS_SOCKET_PATH": "/tmp/custom.sock",
    ])
    #expect(explicitPath == "/tmp/custom.sock")

    let localPath = CasProxy.resolvedSocketPath(environment: [:])
    #expect(localPath.hasPrefix("/tmp/swift-mk-cas-local-1-"))
    #expect(localPath.hasSuffix(".sock"))
  }
}
