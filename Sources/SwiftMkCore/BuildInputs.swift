//
//  BuildInputs.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - BuildInputs

public enum BuildInputs {
  private static let extensions = SourceDigest.sourceExtensions.union([
    "xcconfig", "plist", "cpp", "cxx", "cc", "hpp", "hxx", "hh", "mm",
  ])
  private static let productKey = "SWIFT_MK_BUILD_PRODUCTS"
  private static let inputKey = "SWIFT_MK_BUILD_INPUTS"
  private static let settingsKeys: Set<String> = [
    inputKey, productKey, "SWIFT_MK_BUILD_SETTINGS", "SWIFT_MK_BUILD_VARIANT", "SWIFT_BUILD_CMD",
    "SWIFT_GENERATE_CMD", "SWIFT_MK_GENERATE_OUTPUTS", "SWIFT_XCODE_CONFIGURATION",
    "CONFIG", "DEVELOPMENT_TEAM", "CODE_SIGN_IDENTITY",
  ]

  private enum InputError: Error, CustomStringConvertible {
    case git(Int32, String)
    case invalidPath(String)
    case unmatchedQuote

    var description: String {
      switch self {
      case let .git(status, output):
        return "git ls-files exited \(status): \(output)"
      case .invalidPath(let path):
        return "Make cannot use the build input \(path.debugDescription). Rename the file."
      case .unmatchedQuote:
        return "Close the quote in the build input or product list."
      }
    }
  }

  public static func prerequisites(
    settings: String?,
    make: Bool,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> String {
    let variant = environment["SWIFT_MK_BUILD_VARIANT"] ?? ""
    if !variant.isEmpty, variant.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9_.-]*/) == nil {
      throw InputError.invalidPath(variant)
    }
    let inputs = try paths(environment[inputKey] ?? "")
    let products = try paths(environment[productKey] ?? "")
    let generated = try paths(environment["SWIFT_MK_GENERATE_OUTPUTS"] ?? "")
    let sources = try sourcePaths(excluding: products + generated).union(inputs)
    var entries = sources
    entries.formUnion(try makefiles(environment["_SWIFT_MK_MAKEFILES"] ?? ""))
    let present = products.filter { FileManager.default.fileExists(atPath: $0) }
    var force = present.count != products.count
    entries.formUnion(present)
    let escaped = try entries.sorted().map(escape)
    if let settings {
      let changed = try writeSettings(at: settings, sources: sources, environment: environment)
      force = force || changed || changedWithinStampSecond(entries, settings: settings)
    }
    if make {
      let prefix = force ? "__swift_mk_inputs_ok__ .swift-mk-force" : "__swift_mk_inputs_ok__"
      return ([prefix] + escaped).joined(separator: " ")
    }
    return escaped.joined(separator: " ")
  }

  /// GNU Make 3.81 can compare timestamps at whole-second precision.
  private static func changedWithinStampSecond(_ entries: Set<String>, settings: String) -> Bool {
    let stamp = URL(fileURLWithPath: settings).deletingLastPathComponent()
      .appendingPathComponent("stamp")
    var recorded = stat()
    guard stat(stamp.path, &recorded) == 0 else { return true }
    for path in entries.union([settings]) {
      var input = stat()
      guard stat(path, &input) == 0 else { continue }
      #if os(macOS)
        let modified = input.st_mtimespec
        let built = recorded.st_mtimespec
      #else
        let modified = input.st_mtim
        let built = recorded.st_mtim
      #endif
      if modified.tv_sec == built.tv_sec, modified.tv_nsec > built.tv_nsec { return true }
    }
    return false
  }

  private static func sourcePaths(excluding omitted: [String]) throws -> Set<String> {
    Output.debug("build-inputs: listing tracked and unignored source files")
    let result = Shell.run(
      "git", ["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "."])
    guard result.status == 0 else { throw InputError.git(result.status, result.combined) }
    var paths: Set<String> = []
    for entry in result.stdout.split(separator: "\0") {
      let path = String(entry)
      let file = path as NSString
      let components = file.pathComponents
      guard
        extensions.contains(file.pathExtension.lowercased())
          || file.lastPathComponent == "Package.resolved" || file.lastPathComponent == "project.yml"
          || components.first == "Tuist"
      else { continue }
      guard !SourceDigest.digestExcludedDirectories.contains(where: components.contains),
        !DeadcodeCoverageCompleteness.isUnder(path, anyOf: omitted),
        FileManager.default.fileExists(atPath: path)
      else { continue }
      paths.insert(path)
      var parent = file.deletingLastPathComponent
      while !parent.isEmpty, paths.insert(parent).inserted {
        parent = (parent as NSString).deletingLastPathComponent
      }
    }
    return paths
  }

  /// GNU Make lists included Makefiles without quoting spaces. A directory
  /// prefix cannot end a Makefile path.
  private static func makefiles(_ list: String) throws -> [String] {
    var paths: [String] = []
    var remaining = list[...].drop(while: \.isWhitespace)
    while !remaining.isEmpty {
      var end = remaining.startIndex
      var isDirectory: ObjCBool = false
      repeat {
        end = remaining[end...].firstIndex(where: \.isWhitespace) ?? remaining.endIndex
        let path = String(remaining[..<end])
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
          !isDirectory.boolValue
        {
          paths.append(path)
          break
        }
        guard end < remaining.endIndex else { throw InputError.invalidPath(String(remaining)) }
        end = remaining.index(after: end)
      } while true
      remaining = remaining[end...].drop(while: \.isWhitespace)
    }
    return paths
  }

  private static func writeSettings(
    at path: String, sources: Set<String>, environment: [String: String]
  ) throws -> Bool {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let values = try encoder.encode(environment.filter { settingsKeys.contains($0.key) })
    // Store only a change indicator for settings. Make compares the timestamps of source files.
    let key = SourceDigest.fnv1aHex(values.base64EncodedString())
    let contents = key + "\n" + sources.sorted().joined(separator: "\n") + "\n"
    let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return try Text.writeIfChanged(contents, toFile: path)
  }

  private static func escape(_ path: String) throws -> String {
    guard !path.contains(where: \.isNewline) else { throw InputError.invalidPath(path) }
    var escaped = ""
    for character in path {
      if " \t#*?[]:|;".contains(character) { escaped.append("\\") }
      if character == "$" { escaped.append("$") }
      escaped.append(character)
    }
    return escaped
  }

  /// Accept quoted paths and the backslash escapes that Make uses for spaces.
  private static func paths(_ list: String) throws -> [String] {
    var paths: [String] = []
    var path = ""
    var quote: Character?
    var escaped = false
    for character in list {
      if escaped {
        path.append(character)
        escaped = false
      } else if character == "\\", quote != "'" {
        escaped = true
      } else if let delimiter = quote {
        if character == delimiter {
          quote = nil
        } else {
          path.append(character)
        }
      } else if character == "'" || character == "\"" {
        quote = character
      } else if character.isWhitespace {
        if !path.isEmpty { paths.append(path) }
        path = ""
      } else {
        path.append(character)
      }
    }
    guard quote == nil, !escaped else { throw InputError.unmatchedQuote }
    if !path.isEmpty { paths.append(path) }
    return paths
  }
}
