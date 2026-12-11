//
//  CasProxy.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CasProxy

/// Starts a local `gha-mac-broker cas-proxy` daemon and exports its Unix domain
/// socket path to `$GITHUB_ENV` so Xcode and SwiftPM builds share a remote
/// LLVM compilation cache.
public enum CasProxy {
  static let defaultPoolPort = "8081"
  static let defaultBrokerReleaseBase =
    "https://github.com/agoodkind/gha-mac-broker/releases/latest/download"
  static let kvGetValuePath =
    "/compilation_cache_service.keyvalue.v1.KeyValueDB/GetValue"
  static let probeTimeoutSeconds: TimeInterval = 5
  static let probeGraceSeconds: TimeInterval = 2
  static let downloadConnectTimeoutSeconds: TimeInterval = 10
  static let downloadMaxTimeoutSeconds: TimeInterval = 60
  static let readyPollLimit = 50
  static let readyPollIntervalSeconds: TimeInterval = 0.1
  static let authFilePermissions = 0o600
  static let workDirPermissions = 0o700
  static let httpStatusOK = 200
  static let httpSuccessRange = 200..<300
  private static let minimumRouteFieldCount = 2
  private static let minimumChecksumFieldCount = 2

  public struct Dependencies: Sendable {
    public var gatewayIP: @Sendable () -> String?
    public var probeEndpoint: @Sendable (_ url: URL, _ bearerToken: String) -> Int?
    public var downloadFile: @Sendable (_ url: URL, _ destination: URL) -> Bool
    public var sha256: @Sendable (_ filePath: String) -> String?
    public var extractTarball:
      @Sendable (_ archivePath: String, _ destinationDirectory: String) -> Bool
    public var launchProxy:
      @Sendable (_ executablePath: String, _ arguments: [String], _ logPath: String) -> Int32?
    public var isProcessRunning: @Sendable (_ pid: Int32) -> Bool
    public var terminateProcess: @Sendable (_ pid: Int32) -> Void
    public var sleep: @Sendable (_ seconds: TimeInterval) -> Void
    public var architecture: @Sendable () -> String

    @preconcurrency
    public init(
      gatewayIP: @escaping @Sendable () -> String?,
      probeEndpoint: @escaping @Sendable (_ url: URL, _ bearerToken: String) -> Int?,
      downloadFile: @escaping @Sendable (_ url: URL, _ destination: URL) -> Bool,
      sha256: @escaping @Sendable (_ filePath: String) -> String?,
      extractTarball:
        @escaping @Sendable (_ archivePath: String, _ destinationDirectory: String) -> Bool,
      launchProxy:
        @escaping @Sendable (_ executablePath: String, _ arguments: [String], _ logPath: String) ->
        Int32?,
      isProcessRunning: @escaping @Sendable (_ pid: Int32) -> Bool,
      terminateProcess: @escaping @Sendable (_ pid: Int32) -> Void,
      sleep: @escaping @Sendable (_ seconds: TimeInterval) -> Void,
      architecture: @escaping @Sendable () -> String
    ) {
      self.gatewayIP = gatewayIP
      self.probeEndpoint = probeEndpoint
      self.downloadFile = downloadFile
      self.sha256 = sha256
      self.extractTarball = extractTarball
      self.launchProxy = launchProxy
      self.isProcessRunning = isProcessRunning
      self.terminateProcess = terminateProcess
      self.sleep = sleep
      self.architecture = architecture
    }

    public static let live = CasProxy.liveDependencies
  }

  struct LaunchConfiguration {
    let brokerBinaryPath: String
    let upstreamURL: String
    let workDir: String
    let githubEnvPath: String
    let environment: [String: String]
  }

  /// Extract the default gateway address from `route -n get default` output.
  public static func parseGatewayIP(from routeOutput: String) -> String? {
    for line in routeOutput.split(whereSeparator: \.isNewline) {
      let fields = line.split(whereSeparator: \.isWhitespace)
      if fields.count >= minimumRouteFieldCount, fields[0] == "gateway:" {
        let candidate = String(fields[1])
        if !candidate.isEmpty {
          return candidate
        }
      }
    }
    return nil
  }

  /// Derive the `<scheme>://<host>[:<port>]` origin from a capacity URL.
  public static func originURL(from rawURL: String) -> String? {
    let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      let parsed = URLComponents(string: trimmed),
      let scheme = parsed.scheme, !scheme.isEmpty,
      let host = parsed.host, !host.isEmpty
    else {
      return nil
    }
    var origin = URLComponents()
    origin.scheme = scheme
    origin.host = host
    origin.port = parsed.port
    return origin.string
  }

  /// Find the SHA-256 hex digest for `assetName` in a GoReleaser `checksums.txt` file.
  public static func expectedSHA256(checksumsText: String, assetName: String) -> String? {
    for line in checksumsText.split(whereSeparator: \.isNewline) {
      let fields = line.split(whereSeparator: \.isWhitespace)
      if fields.count >= minimumChecksumFieldCount, String(fields[1]) == assetName {
        let digest = String(fields[0]).lowercased()
        if !digest.isEmpty {
          return digest
        }
      }
    }
    return nil
  }

  /// Run CAS proxy startup. Returns `1` only when `GITHUB_ENV` is missing.
  public static func run(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    dependencies: Dependencies = .live
  ) -> Int32 {
    let githubEnvPath = envValue("GITHUB_ENV", in: environment)
    guard !githubEnvPath.isEmpty else {
      Output.error("cas-proxy: GITHUB_ENV is required")
      return 1
    }

    let cacheProfile = envValue("CACHE_PROFILE", in: environment, default: "safe")
    let isForkPR = envValue("IS_FORK_PR", in: environment, default: "false")
    if cacheProfile == "off" || isForkPR == "true" {
      Output.info("cas-proxy: skipping for profile=\(cacheProfile) fork=\(isForkPR)")
      return 0
    }

    guard let workDir = prepareWorkDirectory(environment: environment) else {
      return 0
    }

    if envValue("SWIFT_MK_POOL", in: environment) == "1" {
      return startPoolProxy(
        workDir: workDir,
        githubEnvPath: githubEnvPath,
        environment: environment,
        dependencies: dependencies)
    }

    return startHostedProxy(
      workDir: workDir,
      githubEnvPath: githubEnvPath,
      environment: environment,
      dependencies: dependencies)
  }

  // MARK: - Mode Runners

  private static func startPoolProxy(
    workDir: String,
    githubEnvPath: String,
    environment: [String: String],
    dependencies: Dependencies
  ) -> Int32 {
    let poolCacheRoot = envValue("SWIFT_MK_POOL_CACHE_ROOT", in: environment)
    let brokerBinary = (poolCacheRoot as NSString).appendingPathComponent("bin/gha-mac-broker")
    guard !poolCacheRoot.isEmpty, FileManager.default.isExecutableFile(atPath: brokerBinary) else {
      Output.info("cas-proxy: pool broker binary absent at \(brokerBinary); skipping")
      return 0
    }
    guard let gatewayIP = dependencies.gatewayIP(), !gatewayIP.isEmpty else {
      Output.info("cas-proxy: could not discover pool default gateway; skipping")
      return 0
    }
    let poolPort = envValue("SWIFT_MK_CAS_PORT", in: environment, default: defaultPoolPort)
    let upstreamURL = "http://\(gatewayIP):\(poolPort)"
    let configuration = LaunchConfiguration(
      brokerBinaryPath: brokerBinary,
      upstreamURL: upstreamURL,
      workDir: workDir,
      githubEnvPath: githubEnvPath,
      environment: environment)
    return launchProxy(configuration: configuration, dependencies: dependencies)
  }

  private static func startHostedProxy(
    workDir: String,
    githubEnvPath: String,
    environment: [String: String],
    dependencies: Dependencies
  ) -> Int32 {
    let capacityToken = envValue("CAPACITY_TOKEN", in: environment)
    let capacityURL = envValue("LOCAL_POOL_CAPACITY_URL", in: environment)
    guard !capacityToken.isEmpty, !capacityURL.isEmpty else {
      Output.debug("cas-proxy: hosted CAS coordinates absent; skipping")
      return 0
    }
    guard let upstreamURL = originURL(from: capacityURL) else {
      Output.info("cas-proxy: could not derive origin from \(capacityURL); skipping")
      return 0
    }
    guard let probeURL = URL(string: upstreamURL + kvGetValuePath) else {
      Output.info("cas-proxy: invalid probe URL for \(upstreamURL); skipping")
      return 0
    }
    guard let statusCode = dependencies.probeEndpoint(probeURL, capacityToken) else {
      Output.info("cas-proxy: remote CAS POST probe failed for \(upstreamURL); skipping")
      return 0
    }
    guard statusCode == httpStatusOK else {
      Output.info(
        "cas-proxy: remote CAS POST probe returned HTTP \(statusCode) for \(upstreamURL); skipping"
      )
      return 0
    }
    guard
      let brokerBinary = installHostedBroker(
        workDir: workDir,
        environment: environment,
        dependencies: dependencies)
    else {
      return 0
    }
    let configuration = LaunchConfiguration(
      brokerBinaryPath: brokerBinary,
      upstreamURL: upstreamURL,
      workDir: workDir,
      githubEnvPath: githubEnvPath,
      environment: environment)
    return launchProxy(configuration: configuration, dependencies: dependencies)
  }

  static func envValue(
    _ key: String,
    in environment: [String: String],
    default fallback: String = ""
  ) -> String {
    guard let value = environment[key], !value.isEmpty else {
      return fallback
    }
    return value
  }

  static func brokerArchitectureName(for machine: String) -> String? {
    let normalized = machine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch normalized {
    case "arm64", "aarch64":
      return "arm64"
    case "x86_64", "amd64":
      return "amd64"
    default:
      return nil
    }
  }
}
