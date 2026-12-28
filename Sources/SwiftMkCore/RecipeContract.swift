//
//  RecipeContract.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

#if os(macOS)
  import Darwin
#endif

// MARK: - RecipeContract

public enum RecipeContract {
  private static let marker = "swift-mk-make-parse-complete"
  private static let stopFile = "makecontract-stop.mk"

  /// The final Makefile stops the second parse before Make can execute a recipe.
  public static func validate(makePID: Int32, sharedFile: String) throws {
    guard makePID > 0 else { throw RecipeError("Pass a positive Make process ID.") }
    let invocation = try MakeInvocation.read(pid: makePID)
    guard ["make", "gmake", "gnumake"].contains(invocation.executable.lastPathComponent) else {
      throw RecipeError("Expected GNU Make at PID \(makePID), found \(invocation.executable.path).")
    }
    guard let stop = LintResources.embedded(stopFile), !stop.isEmpty else {
      throw RecipeError("Reinstall swift-mk. The engine lacks \(stopFile).")
    }
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("swift-mk-contract-\(UUID().uuidString).mk")
    try stop.write(to: path, options: .withoutOverwriting)
    defer {
      do {
        try FileManager.default.removeItem(at: path)
      } catch {
        Output.warning("validate-make: could not remove \(path.path): \(error)")
      }
    }
    let replay = try MakeArguments.replay(invocation.arguments, stop: path.path)
    let result = try invocation.run(arguments: replay)
    if let conflict = conflict(in: result.combined, sharedFile: sharedFile) {
      throw RecipeError("\(conflict)\nMake exited \(result.status):\n\(result.combined)")
    }
    guard result.status != 0, result.combined.contains("\(path.path):1: *** \(marker)") else {
      throw RecipeError(
        "Make did not finish checking the recipes. Exit \(result.status):\n\(result.combined)")
    }
  }

  /// Make reports the replacement first, then the original recipe. The consumer
  /// may define a target before or after including the shared file.
  static func conflict(in output: String, sharedFile: String) -> String? {
    let shared = canonical(sharedFile)
    var replacement: Location?
    for line in output.split(whereSeparator: \.isNewline) {
      guard let location = Location(line) else { continue }
      if !location.old {
        replacement = location
        continue
      }
      guard let previous = replacement, previous.target == location.target else { continue }
      let newShared = canonical(previous.path) == shared
      let oldShared = canonical(location.path) == shared
      guard newShared != oldShared else { continue }
      let consumer = newShared ? location : previous
      return "\(consumer.path):\(consumer.line) replaces the shared recipe for \(consumer.target). "
        + "Move the consumer recipe to a separate target and update its callers."
    }
    return nil
  }

  /// Linux permits arbitrary bytes in environment entries. Foundation can pass
  /// only text to the child process. Never print undecodable values.
  static func environmentVariables(_ data: Data) -> [String] {
    data.split(separator: UInt8.zero).compactMap { entry in
      guard let value = String(bytes: entry, encoding: .utf8) else {
        Output.warning("validate-make: skipping a non-UTF-8 environment entry during replay.")
        return nil
      }
      return value
    }
  }

  private static func canonical(_ path: String) -> String {
    URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
  }

  private struct Location {
    let path: String
    let line: String
    let target: String
    let old: Bool

    init?(_ warning: Substring) {
      let pattern =
        /(.+):([0-9]+): warning: (overriding|ignoring old) (?:commands|recipe) for target [\x60'](.+)'/
      guard let match = warning.wholeMatch(of: pattern) else { return nil }
      let (_, file, number, action, name) = match.output
      path = String(file)
      line = String(number)
      target = String(name)
      old = action == "ignoring old"
    }
  }
}

// MARK: - RecipeError

private struct RecipeError: Error, CustomStringConvertible {
  let description: String

  init(_ message: String) {
    description = message
  }
}

// MARK: - MakeInvocation

private struct MakeInvocation {
  let executable: URL
  let arguments: [String]
  let environment: [String: String]

  static func read(pid: Int32) throws -> MakeInvocation {
    #if os(macOS)
      return try darwinInvocation(pid: pid)
    #else
      let directory = URL(fileURLWithPath: "/proc/\(pid)", isDirectory: true)
      let program = try FileManager.default.destinationOfSymbolicLink(
        atPath: directory.appendingPathComponent("exe").path)
      let command = try Data(contentsOf: directory.appendingPathComponent("cmdline"))
      let values = try Data(contentsOf: directory.appendingPathComponent("environ"))
      return try MakeInvocation(
        path: program,
        argv: strings(command),
        variables: RecipeContract.environmentVariables(values))
    #endif
  }

  private init(path: String, argv: [String], variables: [String]) throws {
    guard !path.isEmpty, !argv.isEmpty else {
      throw RecipeError("Cannot read the Make invocation.")
    }
    executable = URL(fileURLWithPath: path)
    arguments = Array(argv.dropFirst())
    var entries: [String: String] = [:]
    for variable in variables {
      guard let separator = variable.firstIndex(of: "=") else { continue }
      entries[String(variable[..<separator])] = String(
        variable[variable.index(after: separator)...])
    }
    entries["LC_ALL"] = "C"
    environment = entries
  }

  #if !os(macOS)
    private static func strings(_ bytes: Data) throws -> [String] {
      guard !bytes.isEmpty else { return [] }
      let fields = bytes.dropLast().split(separator: UInt8.zero, omittingEmptySubsequences: false)
      return try fields.map { field in
        guard let text = String(bytes: field, encoding: .utf8) else {
          throw RecipeError("Make command arguments must use UTF-8.")
        }
        return text
      }
    }
  #endif

  #if os(macOS)
    private static func darwinInvocation(pid: Int32) throws -> MakeInvocation {
      var query = [CTL_KERN, KERN_PROCARGS2, pid]
      let count = UInt32(query.count)
      var size = sysconf(_SC_ARG_MAX)
      let header = MemoryLayout<Int32>.size
      guard size > header else { throw RecipeError("Cannot read the argument size limit.") }
      var bytes = Data(count: size)
      let status = bytes.withUnsafeMutableBytes { buffer in
        sysctl(&query, count, buffer.baseAddress, &size, nil, 0)
      }
      guard status == 0 else {
        throw RecipeError("Cannot read Make arguments: \(String(cString: strerror(errno))).")
      }
      guard size > header else { throw RecipeError("Make returned an incomplete argument list.") }
      let argc = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
      let payload = bytes[header..<size]
      guard argc > 0, let end = payload.firstIndex(of: 0),
        let path = String(bytes: payload[..<end], encoding: .utf8)
      else { throw RecipeError("Cannot read the Make executable path.") }
      // Darwin separates the executable path and argv with NUL padding.
      var remaining = payload[end...].drop { $0 == 0 }
      var argv: [String] = []
      for _ in 0..<argc {
        argv.append(try readField(&remaining))
      }
      var variables: [String] = []
      while let first = remaining.first, first != 0 {
        variables.append(try readField(&remaining))
      }
      return try MakeInvocation(path: path, argv: argv, variables: variables)
    }

    private static func readField(_ data: inout Data) throws -> String {
      guard let end = data.firstIndex(of: 0),
        let value = String(bytes: data[..<end], encoding: .utf8)
      else { throw RecipeError("Make arguments or environment values are incomplete.") }
      data = data[data.index(after: end)...]
      return value
    }
  #endif

  /// Use Make's original environment. The validation process inherits exported
  /// variables that Make might already have changed during the first parse.
  func run(arguments: [String]) throws -> Shell.Result {
    Output.debug("validate-make: checking shared recipes")
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return Shell.Result(
      status: process.terminationStatus, stdout: "", stderr: Output.decodeCapturedUTF8(output))
  }
}

// MARK: - MakeArguments

private enum MakeArguments {
  private static let options = [
    "directory", "file", "makefile", "include-dir", "old-file", "assume-old", "what-if",
    "new-file", "assume-new", "eval", "jobserver-auth", "jobserver-fds",
  ]

  static func replay(_ arguments: [String], stop: String) throws -> [String] {
    var remaining = arguments[...]
    var result: [String] = []
    var explicitFile = false
    while let argument = remaining.first, argument != "--" {
      remaining.removeFirst()
      guard let option = option(argument) else {
        result.append(argument)
        continue
      }
      guard let value = option.value ?? remaining.popFirst() else {
        throw RecipeError("Make option \(argument) needs a value.")
      }
      if option.directory {
        // Make already changed directories before the first parse.
        if !option.flags.isEmpty { result.append("-" + option.flags) }
        continue
      }
      if option.file {
        guard value != "-" else { throw RecipeError("Use a saved Makefile instead of stdin.") }
        explicitFile = true
      }
      result.append(argument)
      if option.value == nil { result.append(value) }
    }
    if !explicitFile { result += ["-f", try defaultMakefile()] }
    result += ["_SWIFT_MK_VALIDATE_PARSE=1", "_SWIFT_MK_PROVISIONED=1", "-j1", "-f", stop]
    result.append(contentsOf: remaining)
    return result
  }

  private struct Option {
    let directory: Bool
    let file: Bool
    let value: String?
    let flags: String
  }

  private static func option(_ argument: String) -> Option? {
    guard argument.hasPrefix("-") else { return nil }
    if argument.hasPrefix("--") {
      let name = argument.dropFirst("--".count).prefix { $0 != "=" }
      let matches = options.filter { $0.hasPrefix(name) }
      guard let selected = matches.first, matches.count == 1 else { return nil }
      let value = argument.firstIndex(of: "=").map { separator in
        String(argument[argument.index(after: separator)...])
      }
      return Option(
        directory: selected == "directory",
        file: ["file", "makefile"].contains(selected),
        value: value,
        flags: "")
    }
    let flags = argument.dropFirst()
    guard let index = flags.firstIndex(where: { "CfIoWEjlO".contains($0) }),
      !"jlO".contains(flags[index])
    else { return nil }
    let value = flags[flags.index(after: index)...]
    return Option(
      directory: flags[index] == "C",
      file: flags[index] == "f",
      value: value.isEmpty ? nil : String(value),
      flags: String(flags[..<index]))
  }

  private static func defaultMakefile() throws -> String {
    let names = try FileManager.default.contentsOfDirectory(atPath: ".")
    for name in ["GNUmakefile", "makefile", "Makefile"] where names.contains(name) {
      var directory: ObjCBool = false
      if FileManager.default.fileExists(atPath: name, isDirectory: &directory), !directory.boolValue
      {
        return name
      }
    }
    throw RecipeError("Specify the Makefile with -f.")
  }
}
