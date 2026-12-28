//
//  BuildFailureLog.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-04.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - BuildFailureLog

/// Save each failed coverage build in a separate file.
enum BuildFailureLog {
  private static let keepCount = 5

  /// Return the path of the new file and prune older logs for this check.
  static func write(
    output: String,
    logDirectory: String,
    name: String = "deadcode-build"
  ) -> String? {
    let path = "\(logDirectory)/\(name).\(UUID().uuidString).log"
    do {
      try FileManager.default.createDirectory(
        atPath: logDirectory, withIntermediateDirectories: true)
      try output.write(toFile: path, atomically: true, encoding: .utf8)
    } catch {
      Output.error("deadcode: could not write log: \(error)")
      return nil
    }
    prune(in: logDirectory, name: name)
    return path
  }

  /// Keep the most recent build logs and remove older ones so the log directory
  /// does not grow without bound.
  private static func prune(in directory: String, name: String) {
    let fileManager = FileManager.default
    let entries: [String]
    do {
      entries = try fileManager.contentsOfDirectory(atPath: directory)
    } catch {
      Output.error("deadcode: could not list build logs to prune: \(error)")
      return
    }
    let logs = entries.filter { entry in
      entry.hasPrefix("\(name).") && entry.hasSuffix(".log")
    }
    let newestFirst = logs.sorted { first, second in
      modificationDate(of: "\(directory)/\(first)")
        > modificationDate(of: "\(directory)/\(second)")
    }
    for oldLog in newestFirst.dropFirst(keepCount) {
      do {
        try fileManager.removeItem(atPath: "\(directory)/\(oldLog)")
      } catch {
        Output.error("deadcode: could not prune build log \(oldLog): \(error)")
      }
    }
  }

  private static func modificationDate(of path: String) -> Date {
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      return attributes[.modificationDate] as? Date ?? Date.distantPast
    } catch {
      return Date.distantPast
    }
  }
}
