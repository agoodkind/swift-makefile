//
//  LintFileList.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - LintFileList

/// The Swift files that every lint command checks, split by the rules that apply.
struct LintFileList {
  private static let testSuffix = "Tests"
  private static let currentDirectoryPrefix = "./"
  private static let exclusionSettings = [
    "SWIFT_FORMAT_EXCLUDE_PATHS", "LINT_TARGETS_EXCLUDE_PATHS",
    "SWIFTLINT_DEFAULT_EXCLUDE_PATHS", "SWIFTLINT_EXCLUDE_PATHS",
    "SWIFTCHECK_EXTRA_DEFAULT_EXCLUDE_PATHS", "SWIFTCHECK_EXTRA_EXCLUDE_PATHS",
    "PERIPHERY_DEFAULT_EXCLUDE_PATHS", "PERIPHERY_EXCLUDE_PATHS",
  ]

  let app: [String]
  let tests: [String]

  /// Lists app and test files without the paths that match `setting`.
  func all(excluding setting: String) -> [String] {
    Text.filterExclude(app + tests, Text.excludePattern("", Env.get(setting)))
  }

  /// Returns true when a parent folder name ends in `Tests` or the file name ends
  /// in `Tests.swift`.
  static func isTest(_ path: String) -> Bool {
    let components = path.split(separator: "/").map(String.init)
    guard let fileName = components.last else {
      return false
    }
    return fileName.hasSuffix(testSuffix + ".swift")
      || components.dropLast().contains { $0.hasSuffix(testSuffix) }
  }

  /// Lists the Swift files under the working directory that Git does not ignore.
  /// `LINT_FILES`, which `lint-files` and `lint-diff` set, limits the list.
  /// Returns nil after printing the reason when a setting is not usable.
  static func selected(context: PathContext) -> LintFileList? {
    guard exclusionsAreValid() else {
      return nil
    }
    // A nested package runs lint from its own directory, which `context.pwd` stores.
    let directory = PathContext(pwd: context.pwd, cwd: context.pwd)
    var files = LintSourceSet.resolve(context: directory).filter { $0.hasSuffix(".swift") }
    let requested = requestedFiles(directory: context.pwd)
    if !requested.isEmpty {
      let missing = requested.subtracting(files).sorted()
      guard missing.isEmpty else {
        Output.log(
          "lint: LINT_FILES lists paths that are not Swift files in this directory: "
            + missing.joined(separator: ", "))
        return nil
      }
      files = files.filter(requested.contains)
    }
    let written = dropGenerated(files)
    return LintFileList(app: written.filter { !isTest($0) }, tests: written.filter(isTest))
  }

  /// Removes declared generated files.
  static func dropGenerated(_ paths: [String]) -> [String] {
    let generated = Env.words(Env.get("SWIFT_MK_GENERATE_OUTPUTS")).map(normalized)
    return paths.filter { !DeadcodeCoverageCompleteness.isUnder($0, anyOf: generated) }
  }

  /// Removes findings in declared generated files.
  static func dropGenerated(_ findings: [Finding]) -> [Finding] {
    let kept = Set(dropGenerated(findings.map(\.file)))
    return findings.filter { kept.contains($0.file) }
  }

  private static func exclusionsAreValid() -> Bool {
    for setting in exclusionSettings {
      if let pattern = Text.invalidPattern(in: Env.get(setting)) {
        Output.log(
          "lint: \(setting) contains `\(pattern)`, which is not a valid regular expression "
            + "or matches every path")
        return false
      }
    }
    return true
  }

  /// Reads `LINT_FILES`. New lines separate the paths when it contains one, and
  /// spaces separate them otherwise.
  private static func requestedFiles(directory: String) -> Set<String> {
    let setting = Env.get("LINT_FILES")
    var entries = Env.words(setting)
    if setting.contains("\n") {
      entries = setting.components(separatedBy: "\n")
    }
    let paths = entries.map { entry in
      guard entry.hasPrefix(directory) else {
        return normalized(entry)
      }
      return normalized(String(entry.dropFirst(directory.count)))
    }
    return Set(paths.filter { !$0.isEmpty })
  }

  private static func normalized(_ path: String) -> String {
    var result = path
    while result.hasPrefix(currentDirectoryPrefix) {
      result.removeFirst(currentDirectoryPrefix.count)
    }
    while result.hasSuffix("/") {
      result.removeLast()
    }
    return result
  }
}
