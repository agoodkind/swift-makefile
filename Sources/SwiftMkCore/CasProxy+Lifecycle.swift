//
//  CasProxy+Lifecycle.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CasProxy Broker Installation and Launch

extension CasProxy {
  private struct BrokerInstallRequest {
    let tarballPath: String
    let assetName: String
    let workDir: String
    let brokerCacheDir: String
    let cachedBinary: String
  }

  static func installHostedBroker(
    workDir: String,
    environment: [String: String],
    dependencies: Dependencies
  ) -> String? {
    let fileManager = FileManager.default
    let homeDirectory = envValue(
      "HOME", in: environment, default: fileManager.homeDirectoryForCurrentUser.path)
    let defaultCacheDir = (homeDirectory as NSString).appendingPathComponent(
      ".cache/swift-mk/gha-mac-broker")
    let brokerCacheDir = envValue(
      "SWIFT_MK_CAS_BROKER_CACHE_DIR", in: environment, default: defaultCacheDir)
    let cachedBinary = (brokerCacheDir as NSString).appendingPathComponent("gha-mac-broker")
    if fileManager.isExecutableFile(atPath: cachedBinary) {
      Output.debug("cas-proxy: reusing cached broker at \(cachedBinary)")
      return cachedBinary
    }

    let rawArchitecture = dependencies.architecture()
    guard let archName = brokerArchitectureName(for: rawArchitecture) else {
      Output.info("cas-proxy: unsupported Darwin architecture \(rawArchitecture); skipping")
      return nil
    }
    let assetName = "gha-mac-broker_darwin_\(archName).tar.gz"
    let releaseBase = envValue(
      "SWIFT_MK_BROKER_RELEASE_BASE", in: environment, default: defaultBrokerReleaseBase)
    let checksumsPath = (workDir as NSString).appendingPathComponent("checksums.txt")
    let tarballPath = (workDir as NSString).appendingPathComponent(assetName)
    guard
      downloadReleaseAsset(
        fileName: "checksums.txt",
        releaseBase: releaseBase,
        destinationPath: checksumsPath,
        dependencies: dependencies),
      downloadReleaseAsset(
        fileName: assetName,
        releaseBase: releaseBase,
        destinationPath: tarballPath,
        dependencies: dependencies),
      verifyFileSHA256(
        checksumsPath: checksumsPath,
        assetName: assetName,
        filePath: tarballPath,
        dependencies: dependencies)
    else {
      return nil
    }

    let installRequest = BrokerInstallRequest(
      tarballPath: tarballPath,
      assetName: assetName,
      workDir: workDir,
      brokerCacheDir: brokerCacheDir,
      cachedBinary: cachedBinary)
    return extractBrokerBinary(request: installRequest, dependencies: dependencies)
  }

  private static func downloadReleaseAsset(
    fileName: String,
    releaseBase: String,
    destinationPath: String,
    dependencies: Dependencies
  ) -> Bool {
    let trimmedBase = releaseBase.hasSuffix("/") ? String(releaseBase.dropLast()) : releaseBase
    guard let url = URL(string: "\(trimmedBase)/\(fileName)") else {
      Output.info("cas-proxy: invalid release URL for \(fileName); skipping")
      return false
    }
    let destinationURL = URL(fileURLWithPath: destinationPath)
    if !dependencies.downloadFile(url, destinationURL) {
      Output.info("cas-proxy: could not download \(fileName); skipping")
      return false
    }
    return true
  }

  private static func verifyFileSHA256(
    checksumsPath: String,
    assetName: String,
    filePath: String,
    dependencies: Dependencies
  ) -> Bool {
    let checksumsText: String
    do {
      checksumsText = try String(contentsOfFile: checksumsPath, encoding: .utf8)
    } catch {
      Output.info("cas-proxy: could not read checksums.txt: \(error); skipping")
      return false
    }
    guard let expected = expectedSHA256(checksumsText: checksumsText, assetName: assetName) else {
      Output.info("cas-proxy: checksums.txt did not list \(assetName); skipping")
      return false
    }
    guard let actual = dependencies.sha256(filePath),
      actual.lowercased() == expected.lowercased()
    else {
      Output.info("cas-proxy: checksum mismatch for \(assetName); skipping")
      return false
    }
    return true
  }

  private static func extractBrokerBinary(
    request: BrokerInstallRequest,
    dependencies: Dependencies
  ) -> String? {
    let fileManager = FileManager.default
    let extractDir = (request.workDir as NSString).appendingPathComponent("extract")
    do {
      try fileManager.createDirectory(atPath: extractDir, withIntermediateDirectories: true)
      try fileManager.createDirectory(
        atPath: request.brokerCacheDir, withIntermediateDirectories: true)
    } catch {
      Output.error("cas-proxy: could not create broker directories: \(error)")
      return nil
    }
    guard dependencies.extractTarball(request.tarballPath, extractDir) else {
      Output.info("cas-proxy: could not extract \(request.assetName); skipping")
      return nil
    }
    let extractedBinary = (extractDir as NSString).appendingPathComponent("gha-mac-broker")
    guard fileManager.isExecutableFile(atPath: extractedBinary) else {
      Output.info(
        "cas-proxy: extracted archive did not contain executable gha-mac-broker; skipping")
      return nil
    }
    removeFileIfPresent(at: request.cachedBinary, label: "stale cached broker")
    do {
      try fileManager.moveItem(atPath: extractedBinary, toPath: request.cachedBinary)
    } catch {
      Output.error(
        "cas-proxy: could not install cached broker at \(request.cachedBinary): \(error)")
      return nil
    }
    return request.cachedBinary
  }

  static func launchProxy(
    configuration: LaunchConfiguration,
    dependencies: Dependencies
  ) -> Int32 {
    let fileManager = FileManager.default
    let socketPath = resolvedSocketPath(environment: configuration.environment)
    let readyFile = (configuration.workDir as NSString).appendingPathComponent("cas-proxy.ready")
    let fallbackDir = (configuration.workDir as NSString).appendingPathComponent("fallback-cas")
    let logFile = (configuration.workDir as NSString).appendingPathComponent("cas-proxy.log")
    let authFile = (configuration.workDir as NSString).appendingPathComponent("cas-token")

    do {
      try fileManager.createDirectory(atPath: fallbackDir, withIntermediateDirectories: true)
    } catch {
      Output.error("cas-proxy: could not create fallback directory \(fallbackDir): \(error)")
      return 0
    }
    removeFileIfPresent(at: readyFile, label: "stale ready file")
    removeFileIfPresent(at: socketPath, label: "stale socket")

    defer {
      removeFileIfPresent(at: authFile, label: "credentials file")
    }

    guard
      let proxyArgs = buildProxyArguments(
        socketPath: socketPath,
        readyFile: readyFile,
        fallbackDir: fallbackDir,
        authFile: authFile,
        configuration: configuration)
    else {
      return 0
    }

    guard
      let proxyPid = dependencies.launchProxy(
        configuration.brokerBinaryPath, proxyArgs, logFile)
    else {
      return 0
    }

    let becameReady = waitForProxyReady(
      pid: proxyPid,
      readyFile: readyFile,
      dependencies: dependencies)
    removeFileIfPresent(at: authFile, label: "credentials file")

    return finalizeLaunchedProxy(
      becameReady: becameReady,
      proxyPid: proxyPid,
      socketPath: socketPath,
      configuration: configuration,
      dependencies: dependencies)
  }

  private static func buildProxyArguments(
    socketPath: String,
    readyFile: String,
    fallbackDir: String,
    authFile: String,
    configuration: LaunchConfiguration
  ) -> [String]? {
    var proxyArgs = [
      "cas-proxy",
      "-socket", socketPath,
      "-upstream", configuration.upstreamURL,
      "-ready-file", readyFile,
      "-fallback-dir", fallbackDir,
    ]
    let bearerValue = envValue("CAPACITY_TOKEN", in: configuration.environment)
    if !bearerValue.isEmpty {
      guard writeRestrictedFile(at: authFile, content: "\(bearerValue)\n") else {
        return nil
      }
      proxyArgs.append(contentsOf: ["-token-file", authFile])
    }
    return proxyArgs
  }

  private static func finalizeLaunchedProxy(
    becameReady: Bool,
    proxyPid: Int32,
    socketPath: String,
    configuration: LaunchConfiguration,
    dependencies: Dependencies
  ) -> Int32 {
    if becameReady, FileManager.default.fileExists(atPath: socketPath) {
      do {
        try CacheService.appendToFile(
          path: configuration.githubEnvPath,
          text: "SWIFT_MK_CAS_REMOTE_SERVICE_PATH=\(socketPath)\n")
      } catch {
        Output.error("cas-proxy: could not write GITHUB_ENV: \(error)")
        dependencies.terminateProcess(proxyPid)
        removeFileIfPresent(at: socketPath, label: "proxy socket")
        return 0
      }
      Output.info(
        "cas-proxy: ready at \(socketPath) (upstream=\(configuration.upstreamURL), pid=\(proxyPid))"
      )
      return 0
    }

    dependencies.terminateProcess(proxyPid)
    removeFileIfPresent(at: socketPath, label: "proxy socket")
    Output.info(
      "cas-proxy: proxy did not become ready within 5s; continuing without remote CAS")
    return 0
  }

  private static func waitForProxyReady(
    pid: Int32,
    readyFile: String,
    dependencies: Dependencies
  ) -> Bool {
    for _ in 0..<readyPollLimit {
      if FileManager.default.fileExists(atPath: readyFile) {
        return true
      }
      if !dependencies.isProcessRunning(pid) {
        return false
      }
      dependencies.sleep(readyPollIntervalSeconds)
    }
    return FileManager.default.fileExists(atPath: readyFile)
  }

  static func prepareWorkDirectory(environment: [String: String]) -> String? {
    let fileManager = FileManager.default
    let fallbackTemp = envValue("TMPDIR", in: environment, default: "/tmp")
    let tempRoot = envValue("RUNNER_TEMP", in: environment, default: fallbackTemp)
    let pid = ProcessInfo.processInfo.processIdentifier
    let workDir = (tempRoot as NSString).appendingPathComponent(
      "swift-mk-cas-proxy-\(pid)-\(UUID().uuidString)")
    do {
      try fileManager.createDirectory(atPath: tempRoot, withIntermediateDirectories: true)
      if fileManager.fileExists(atPath: workDir) {
        try fileManager.removeItem(atPath: workDir)
      }
      try fileManager.createDirectory(
        atPath: workDir,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: workDirPermissions])
      return workDir
    } catch {
      Output.error("cas-proxy: could not prepare work directory \(workDir): \(error)")
      return nil
    }
  }

  static func resolvedSocketPath(environment: [String: String]) -> String {
    let explicitSocket = envValue("SWIFT_MK_CAS_SOCKET_PATH", in: environment)
    if !explicitSocket.isEmpty {
      return explicitSocket
    }
    if envValue("GITHUB_ACTIONS", in: environment) == "true" {
      return "/tmp/swift-mk-cas.sock"
    }
    let runID = envValue("GITHUB_RUN_ID", in: environment, default: "local")
    let attempt = envValue("GITHUB_RUN_ATTEMPT", in: environment, default: "1")
    let pid = ProcessInfo.processInfo.processIdentifier
    return "/tmp/swift-mk-cas-\(runID)-\(attempt)-\(pid).sock"
  }

  private static func writeRestrictedFile(at path: String, content: String) -> Bool {
    let fileManager = FileManager.default
    removeFileIfPresent(at: path, label: "existing credentials file")
    let created = fileManager.createFile(
      atPath: path,
      contents: Data(content.utf8),
      attributes: [.posixPermissions: authFilePermissions])
    if !created {
      Output.error("cas-proxy: could not write credentials file at \(path)")
      return false
    }
    return true
  }

  private static func removeFileIfPresent(at path: String, label: String) {
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: path) else {
      return
    }
    do {
      try fileManager.removeItem(atPath: path)
    } catch {
      Output.warning("cas-proxy: could not remove \(label) at \(path): \(error)")
    }
  }
}
