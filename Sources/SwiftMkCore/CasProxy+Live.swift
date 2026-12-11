//
//  CasProxy+Live.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// MARK: - HTTPProbeBox

/// Thread-safe holder for synchronous URLSession probe results.
private final class HTTPProbeBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storedStatusCode: Int?

  func store(_ statusCode: Int?) {
    lock.lock()
    storedStatusCode = statusCode
    lock.unlock()
  }

  var statusCode: Int? {
    lock.lock()
    defer { lock.unlock() }
    return storedStatusCode
  }
}

// MARK: - DownloadResultBox

/// Thread-safe holder for synchronous URLSession download results.
private final class DownloadResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storedSucceeded = false

  func store(_ succeeded: Bool) {
    lock.lock()
    storedSucceeded = succeeded
    lock.unlock()
  }

  var succeeded: Bool {
    lock.lock()
    defer { lock.unlock() }
    return storedSucceeded
  }
}

// MARK: - Live Dependencies

extension CasProxy {
  static let liveDependencies = Dependencies(
    gatewayIP: liveGatewayIP,
    probeEndpoint: liveProbeEndpoint,
    downloadFile: liveDownloadFile,
    sha256: liveSHA256,
    extractTarball: liveExtractTarball,
    launchProxy: liveLaunchProxy,
    isProcessRunning: liveIsProcessRunning,
    terminateProcess: liveTerminateProcess,
    sleep: liveSleep,
    architecture: liveArchitecture
  )

  private static func liveGatewayIP() -> String? {
    Output.debug("cas-proxy: discovering default gateway")
    let result = Shell.run("route", ["-n", "get", "default"])
    guard result.status == 0 else {
      return nil
    }
    return parseGatewayIP(from: result.stdout)
  }

  private static func liveProbeEndpoint(url: URL, bearerToken: String) -> Int? {
    Output.debug("cas-proxy: probing endpoint \(url.absoluteString)")
    var request = URLRequest(url: url, timeoutInterval: probeTimeoutSeconds)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
    request.httpBody = Data("{}".utf8)

    let box = HTTPProbeBox()
    let semaphore = DispatchSemaphore(value: 0)
    let task = URLSession.shared.dataTask(with: request) { _, response, error in
      if error == nil, let httpResponse = response as? HTTPURLResponse {
        box.store(httpResponse.statusCode)
      }
      semaphore.signal()
    }
    task.resume()
    let deadline = probeTimeoutSeconds + probeGraceSeconds
    if semaphore.wait(timeout: .now() + deadline) == .timedOut {
      task.cancel()
      return nil
    }
    return box.statusCode
  }

  private static func liveDownloadFile(url: URL, destination: URL) -> Bool {
    Output.debug("cas-proxy: downloading \(url.absoluteString)")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = downloadConnectTimeoutSeconds
    configuration.timeoutIntervalForResource = downloadMaxTimeoutSeconds
    let session = URLSession(configuration: configuration)
    defer {
      session.finishTasksAndInvalidate()
    }

    let request = URLRequest(url: url, timeoutInterval: downloadMaxTimeoutSeconds)
    let box = DownloadResultBox()
    let semaphore = DispatchSemaphore(value: 0)
    let task = session.downloadTask(with: request) { tempURL, response, error in
      guard error == nil,
        let httpResponse = response as? HTTPURLResponse,
        httpSuccessRange.contains(httpResponse.statusCode),
        let tempURL
      else {
        semaphore.signal()
        return
      }
      let fileManager = FileManager.default
      if fileManager.fileExists(atPath: destination.path) {
        do {
          try fileManager.removeItem(atPath: destination.path)
        } catch {
          Output.warning("cas-proxy: could not remove \(destination.path): \(error)")
        }
      }
      do {
        try fileManager.moveItem(atPath: tempURL.path, toPath: destination.path)
        box.store(true)
      } catch {
        Output.error("cas-proxy: could not save download \(destination.path): \(error)")
      }
      semaphore.signal()
    }
    task.resume()
    let deadline = downloadMaxTimeoutSeconds + probeGraceSeconds
    if semaphore.wait(timeout: .now() + deadline) == .timedOut {
      task.cancel()
      return false
    }
    return box.succeeded
  }

  private static func liveSHA256(filePath: String) -> String? {
    Output.debug("cas-proxy: computing sha256 for \(filePath)")
    let result = Shell.run("shasum", ["-a", "256", filePath])
    guard result.status == 0 else {
      return nil
    }
    return result.stdout.split(whereSeparator: \.isWhitespace).first.map { field in
      String(field).lowercased()
    }
  }

  private static func liveExtractTarball(
    archivePath: String, destinationDirectory: String
  ) -> Bool {
    Output.debug("cas-proxy: extracting \(archivePath) to \(destinationDirectory)")
    let result = Shell.run("tar", ["-xzf", archivePath, "-C", destinationDirectory])
    return result.status == 0
  }

  private static func liveLaunchProxy(
    executablePath: String,
    arguments: [String],
    logPath: String
  ) -> Int32? {
    Output.debug("cas-proxy: launching \(executablePath)")
    let fileManager = FileManager.default
    guard fileManager.createFile(atPath: logPath, contents: nil) else {
      Output.error("cas-proxy: could not create log file \(logPath)")
      return nil
    }
    let logHandle: FileHandle
    do {
      logHandle = try FileHandle(forWritingTo: URL(fileURLWithPath: logPath))
    } catch {
      Output.error("cas-proxy: could not open log file \(logPath): \(error)")
      return nil
    }
    defer {
      do {
        try logHandle.close()
      } catch {
        Output.warning("cas-proxy: could not close parent log handle: \(error)")
      }
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: executablePath)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = logHandle
    process.standardError = logHandle
    do {
      try process.run()
    } catch {
      Output.error("cas-proxy: could not launch \(executablePath): \(error)")
      return nil
    }
    return process.processIdentifier
  }

  private static func liveIsProcessRunning(pid: Int32) -> Bool {
    var waitStatus: Int32 = 0
    let reaped = waitpid(pid, &waitStatus, WNOHANG)
    if reaped > 0 {
      return false
    }
    return kill(pid, 0) == 0
  }

  private static func liveTerminateProcess(pid: Int32) {
    _ = kill(pid, SIGTERM)
  }

  private static func liveSleep(seconds: TimeInterval) {
    let tick = DispatchSemaphore(value: 0)
    _ = tick.wait(timeout: .now() + seconds)
  }

  private static func liveArchitecture() -> String {
    Output.debug("cas-proxy: probing machine architecture")
    let result = Shell.run("uname", ["-m"])
    return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
