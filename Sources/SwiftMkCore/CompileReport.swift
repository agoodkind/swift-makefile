//
//  CompileReport.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-20.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Synchronization

// MARK: - CompileReport

struct CompileReport: Sendable {
  private(set) var hits = 0
  private(set) var misses = 0
  private(set) var keys: [String] = []
  private var xcodeKey: String?
  private(set) var metrics: (hits: Int, misses: Int)?
  private var seen: Set<String> = []
  private var pending = Data()
  private static let maxPending = 65_536
  private static let encodedLength = 90
  private static let newline: UInt8 = 10

  mutating func process(_ data: Data, verbose: Bool) -> Data {
    pending.append(data)
    var output = Data()
    while let index = pending.firstIndex(of: Self.newline) {
      let line = pending[...index]
      if let diagnostic = String(data: line, encoding: .utf8), observe(diagnostic), !verbose {
        pending.removeSubrange(...index)
        continue
      }
      output.append(line)
      pending.removeSubrange(...index)
    }
    if pending.count > Self.maxPending {
      output.append(pending)
      pending.removeAll()
    }
    return output
  }

  mutating func finish() -> Data {
    defer { pending.removeAll() }
    return pending
  }

  // A local lookup can miss before the remote lookup succeeds. Only replay decides the job.
  private mutating func observeXcode(_ line: String) -> Bool {
    let note = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if note == "Cache hit" || note == "Cache miss" { return true }
    guard note.hasPrefix("note: ") else { return false }
    if let match = note.firstMatch(of: /^note: (\d+) hits? \/ (\d+) cacheable tasks?\b/),
      let reused = Int(match.1), let total = Int(match.2), total >= reused
    {
      metrics = (reused, total - reused)
      return false
    }
    let text = note.dropFirst("note: ".count).lowercased()
    if text.hasPrefix("replay cache hit") || text.hasPrefix("replay cache miss") {
      defer { xcodeKey = nil }
      if text.hasPrefix("replay cache hit") {
        hits += 1
        if let xcodeKey, keys.count < Self.maxPending { keys.append(xcodeKey) }
      } else {
        misses += 1
      }
      return true
    }
    if text.hasPrefix("local cache ") || text.hasPrefix("remote cache "),
      let start = note.range(of: "key: ")
    {
      let key = note[start.upperBound...].prefix { !$0.isWhitespace }
      xcodeKey = key.hasPrefix("0~") && key.utf8.count == Self.encodedLength ? String(key) : nil
      return true
    }
    return text.hasPrefix("using cas output ") || text.hasPrefix("uploaded cas output ")
      || text == "cache key query miss" || text == "cache key query hit"
  }

  private mutating func observe(_ line: String) -> Bool {
    if line.hasPrefix("note: ") || line.hasPrefix("Cache ") {
      return observeXcode(line)
    }
    guard line.contains("llvmcas://") || line.contains("'0~") else { return false }
    let hit =
      line.contains("remark: cache hit for input file ")
      || line.contains("[-Rcompile-job-cache-hit]")
    let miss =
      line.contains("remark: cache miss for input file ")
      || line.contains("[-Rcompile-job-cache-miss]")
    guard hit || miss else { return line.contains("remark: replay output file ") }
    if let start = line.range(of: "'0~"),
      let end = line[start.upperBound...].firstIndex(of: "'")
    {
      let key = "0~" + line[start.upperBound..<end]
      if key.utf8.count == Self.encodedLength, seen.count < Self.maxPending {
        guard seen.insert(key).inserted else { return true }
        if hit { keys.append(key) }
      }
    }
    if hit { hits += 1 } else { misses += 1 }
    return true
  }
}

// MARK: - CompilerActivity

final class CompilerActivity: Sendable {
  private let outputCounts = Mutex(CompileReport())
  private let errorCounts = Mutex(CompileReport())
  private let compiler: String
  private let socket: String?
  private let verbose: Bool
  private let session: String

  init?(executable: String, arguments: [String], environment: [String: String]) {
    let xcode = executable == "xcodebuild" || (executable == "tuist" && arguments.first == "test")
    let words: [String]
    let prefix: String
    if xcode {
      guard arguments.contains("COMPILATION_CACHE_ENABLE_CACHING=YES") else { return nil }
      compiler = "Xcode"
      prefix = "COMPILATION_CACHE_REMOTE_SERVICE_PATH="
      words = arguments
    } else {
      guard let flags = Self.swiftFlags(executable, arguments) else { return nil }
      compiler = "SwiftPM"
      prefix = "remote-service-path="
      words = flags
    }
    socket = words.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    if let socket {
      let response = Self.post(socket, path: "/cas/observe", options: [])
      session = response.status == 0 ? response.stdout : ""
    } else {
      session = ""
    }
    let key = xcode ? "SWIFT_MK_XCODE_CACHE_DIAGNOSTICS" : "SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS"
    let diagnostics = Env.get(key, in: environment)
    verbose = ["1", "true", "on", "yes"].contains(diagnostics?.lowercased() ?? "")
  }

  private static func swiftFlags(_ executable: String, _ arguments: [String]) -> [String]? {
    let words: [String]
    if executable == "/bin/sh", arguments.first == "-c", let command = arguments.last,
      Build.isBareSwiftCompile(command)
    {
      words = Env.shellWords(command)
    } else if executable == "swift" {
      words = arguments
    } else {
      return nil
    }
    return words.contains("-Rcache-compile-job") ? words : nil
  }

  func output(_ chunk: Data) -> Data {
    outputCounts.withLock { $0.process(chunk, verbose: verbose) }
  }

  func errors(_ chunk: Data) -> Data {
    errorCounts.withLock { $0.process(chunk, verbose: verbose) }
  }

  func finish() {
    Output.forwardStandardOutput(outputCounts.withLock { $0.finish() })
    Output.forwardStandardError(errorCounts.withLock { $0.finish() })
    let output = outputCounts.withLock { $0 }
    let errors = errorCounts.withLock { $0 }
    let metrics = output.metrics ?? errors.metrics
    let hits = metrics?.hits ?? (output.hits + errors.hits)
    let misses = metrics?.misses ?? (output.misses + errors.misses)
    let total = hits + misses
    let rate =
      total == 0
      ? ""
      : " (\((Double(hits) / Double(total)).formatted(.percent.precision(.fractionLength(1)))))"
    Output.logError("\(compiler) CAS compiler cache: \(hits) hits, \(misses) misses\(rate).")
    guard let socket, !session.isEmpty else { return }
    let keys = output.keys + errors.keys
    let payload = Summary(
      compilerHits: hits,
      compilerMisses: misses,
      session: session,
      keys: keys.count <= hits ? keys : [])
    submit(payload, to: socket)
  }

  private struct Summary: Encodable {
    let compilerHits: Int
    let compilerMisses: Int
    let session: String
    let keys: [String]
  }

  private func submit(_ payload: Summary, to socket: String) {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    let fileManager = FileManager.default
    let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let file = directory.appendingPathComponent("counts.json")
    do {
      let permissions = 0o700
      try fileManager.createDirectory(
        at: directory,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: permissions])
      defer {
        do { try fileManager.removeItem(at: directory) } catch {
          Output.warning("Cannot remove the temporary compiler report: \(error)")
        }
      }
      try encoder.encode(payload).write(to: file)
      let request = Self.post(
        socket, path: "/cas/reports/", options: ["--data-binary", "@\(file.path)"])
      if request.status == 0 { Output.debug("Submitted the compiler cache report.") }
    } catch {
      Output.warning("Cannot write compiler cache report: \(error)")
    }
  }

  static func repository(from origin: String) -> String? {
    let remote = origin.trimmingCharacters(in: .whitespacesAndNewlines)
    let prefixes = ["git@github.com:", "https://github.com/", "ssh://git@github.com/"]
    guard let prefix = prefixes.first(where: { remote.hasPrefix($0) }) else { return nil }
    var path = String(remote.dropFirst(prefix.count))
    if path.hasSuffix(".git") { path.removeLast(".git".count) }
    guard path.range(of: #"^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil
    else { return nil }
    return path.lowercased()
  }

  static func scopedSocket(_ path: String, environment: [String: String]) -> String {
    guard Env.get("GITHUB_REPOSITORY", in: environment)?.isEmpty != false else { return path }
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      guard attributes[.type] as? FileAttributeType == .typeSocket else { return path }
    } catch {
      Output.warning("Cannot inspect the cache proxy socket: \(error)")
      return path
    }
    let origin = Shell.run("git", ["remote", "get-url", "origin"])
    guard origin.status == 0, let repo = repository(from: origin.stdout) else {
      Output.warning("The cache proxy cannot identify the local repository.")
      return path
    }
    let lookup = post(
      path, path: "/cas/scope", options: ["--header", "X-Cas-Repository: \(repo)"])
    let scopedPath = lookup.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard lookup.status == 0, scopedPath.hasPrefix("/"),
      FileManager.default.fileExists(atPath: scopedPath)
    else {
      Output.warning("The cache proxy did not provide a repository socket for \(repo).")
      return path
    }
    return scopedPath
  }

  private static func post(_ socket: String, path: String, options: [String]) -> Shell.Result {
    Output.debug("Sending a local cache proxy request to \(path)")
    let result = Shell.run(
      "curl",
      [
        "--disable", "--silent", "--show-error", "--fail-with-body", "--max-time", "3", "--noproxy",
        "*",
        "--unix-socket", socket, "--request", "POST", "http://localhost\(path)",
      ] + options)
    if result.status != 0 {
      Output.warning("Cache proxy \(path) exited \(result.status): \(result.combined)")
    }
    return result
  }
}
