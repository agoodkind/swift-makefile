//
//  Logging.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-03.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - Logging

/// Write diagnostics for each concern to a separate JSONL file.
public enum Logging {
  public static let logDirectory = ".make/logs"
  private static let fallbackConcern = "swift-mk"

  nonisolated(unsafe) private static var recording = false
  private static let stateLock = NSRecursiveLock()

  nonisolated(unsafe) private static let timestampFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  private static func withStateLock<T>(_ run: () throws -> T) rethrows -> T {
    stateLock.lock()
    defer { stateLock.unlock() }
    return try run()
  }

  private static var activeLogDirectory: String {
    let root = Env.get("SWIFT_MK_ROOT").trimmingCharacters(in: .whitespacesAndNewlines)
    if !root.isEmpty {
      return (root as NSString).appendingPathComponent(logDirectory)
    }
    return logDirectory
  }

  /// A failed log write must not trigger another write through Output.error.
  public static func record(_ message: String, level: String) {
    withStateLock {
      if recording {
        return
      }
      recording = true
      defer { recording = false }
      let payload: [String: String] = [
        "time": timestampFormatter.string(from: Date()),
        "level": level,
        "msg": message,
      ]
      let data: Data
      do {
        data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
      } catch {
        Output.error("swift-mk logging: encode record: \(error)")
        return
      }
      guard let line = String(data: data, encoding: .utf8) else {
        return
      }
      appendLine(line, toConcern: concern(of: message))
    }
  }

  private static func concern(of message: String) -> String {
    // swift-mk diagnostics use a "<concern>: detail" or "<concern> detail"
    // form, so the concern is the leading token up to the first colon or
    // space. That splits records into per-concern files such as lint.jsonl
    // and audit.jsonl, mirroring the go router.
    let boundary = message.firstIndex { $0 == ":" || $0 == " " }
    if let boundary, boundary != message.startIndex {
      return String(message[message.startIndex..<boundary])
    }
    return fallbackConcern
  }

  private static func appendLine(_ line: String, toConcern concern: String) {
    ensureLogDirectory()
    let path = "\(activeLogDirectory)/\(concern).jsonl"
    let data = Data((line + "\n").utf8)
    guard let handle = FileHandle(forWritingAtPath: path) else {
      FileManager.default.createFile(atPath: path, contents: data)
      return
    }
    handle.seekToEndOfFile()
    handle.write(data)
    do {
      try handle.close()
    } catch {
      Output.error("swift-mk logging: close log file: \(error)")
    }
  }

  private static func ensureLogDirectory() {
    do {
      try FileManager.default.createDirectory(
        atPath: activeLogDirectory, withIntermediateDirectories: true)
    } catch {
      Output.error("swift-mk logging: create log directory: \(error)")
    }
  }
}
