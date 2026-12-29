//
//  CIWorkflowSupport.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import SwiftMkPipe

// MARK: - CIWorkflowSupport

struct CIWorkflowSupport {
  struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ message: String) { description = message }
  }

  struct Command {
    let executable: String
    let arguments: [String]
    let environment: [String: String]
    let input: String?
    let stream: Bool
    let sensitiveValues: [String]

    init(
      executable: String,
      arguments: [String],
      environment: [String: String],
      input: String?,
      stream: Bool,
      sensitiveValues: [String] = []
    ) {
      self.executable = executable
      self.arguments = arguments
      self.environment = environment
      self.input = input
      self.stream = stream
      self.sensitiveValues = sensitiveValues
    }
  }

  /// Buffers streamed bytes to newline boundaries and redacts sensitive values
  /// before forwarding, so long-running commands with credentials in their
  /// environment still stream live output without leaking secrets across chunks.
  final class RedactingLineForwarder: @unchecked Sendable {
    private let lock = NSLock()
    private let sensitiveValues: [String]
    private var pending = Data()

    init(sensitiveValues: [String]) {
      self.sensitiveValues = sensitiveValues
    }

    func append(_ chunk: Data) -> Data {
      guard !chunk.isEmpty else { return Data() }
      let ready: Data
      lock.lock()
      pending.append(chunk)
      if let newlineIndex = pending.lastIndex(of: UInt8(ascii: "\n")) {
        let split = pending.index(after: newlineIndex)
        ready = Data(pending[..<split])
        pending = Data(pending[split...])
      } else {
        ready = Data()
      }
      lock.unlock()
      return redactData(ready)
    }

    func flush() -> Data {
      lock.lock()
      let remaining = pending
      pending = Data()
      lock.unlock()
      return redactData(remaining)
    }

    private func redactData(_ data: Data) -> Data {
      guard !data.isEmpty else { return Data() }
      guard !sensitiveValues.isEmpty else { return data }
      let text = Output.decodeCapturedUTF8(data)
      return Data(CIWorkflowSupport.redactText(text, values: sensitiveValues).utf8)
    }
  }

  var environment = ProcessInfo.processInfo.environment
  var execute: (Command) throws -> Shell.Result = launch
  var append: (String, String) throws -> Void = CacheService.appendToFile
  var log: (String) -> Void = Output.logError
  var now: () -> Date = Date.init
  var sleep: (TimeInterval) -> Void = Thread.sleep
  private(set) var provision = false

  func make(target: String, release: Bool = false, provisioning: Bool = false) throws {
    Output.debug("ci: running make \(target)")
    log("ci: running make \(target)")
    var arguments = [target] + Env.shellWords(value("MAKE_ARGS") ?? "")
    if let identity = value("CERT_SHA1") {
      arguments.append("CODE_SIGN_IDENTITY=\(identity)")
      if release { arguments.append("DMG_SIGN_IDENTITY=\(identity)") }
    }
    if let keychain = value("CODE_SIGN_KEYCHAIN") {
      arguments.append("CODE_SIGN_KEYCHAIN=\(keychain)")
    }
    if let team = value("TEAM_ID") {
      arguments.append("DEVELOPMENT_TEAM=\(team)")
    }
    var step = self
    step.provision = provisioning || release
    try step.run("make", arguments, stream: true)
  }

  func value(_ key: String) -> String? {
    guard let value = environment[key], !value.isEmpty else { return nil }
    return value
  }

  func require(_ key: String) throws -> String {
    guard let value = value(key) else { throw Failure("Set \(key).") }
    return value
  }

  func seconds(_ key: String, default fallback: TimeInterval) throws -> TimeInterval {
    guard let raw = value(key) else { return fallback }
    guard let number = UInt(raw) else { throw Failure("Set \(key) to a nonnegative integer.") }
    return TimeInterval(number)
  }

  func write(_ outputs: [(String, String)]) throws {
    let path = try require("GITHUB_OUTPUT")
    var content = ""
    for (key, value) in outputs {
      guard !value.contains(where: \.isNewline) else {
        throw Failure("Use a single line for \(key).")
      }
      content += "\(key)=\(value)\n"
    }
    Output.debug("ci: writing workflow outputs")
    try append(path, content)
  }

  private static let appStoreKeys = [
    "APPLE_NOTARY_KEY_BASE64", "APPLE_NOTARY_KEY_ID", "APPLE_NOTARY_ISSUER_ID",
  ]
  private static let minimumMultilineRedactionLength = 8
  private static let githubKeys = ["GH_TOKEN", "GITHUB_TOKEN"]
  private static let sensitiveKeys =
    appStoreKeys + githubKeys + [
      "APPLE_DEVELOPER_ID_P12_BASE64", "APPLE_DEVELOPER_ID_P12_PASSWORD",
      "CAPACITY_TOKEN", "LOCAL_POOL_CAPACITY_TOKEN", "CAS_AUTH_TOKEN",
    ]

  private func childEnvironment(_ executable: String, _ arguments: [String]) -> [String: String] {
    let engine = executable == value("SWIFT_MK_BIN")
    let github = executable == "gh" || (engine && arguments.first == "verify-release")
    let apple = provision || (engine && arguments.first == "notarize")
    var child = environment
    for key in Self.sensitiveKeys {
      if github, Self.githubKeys.contains(key) { continue }
      if apple, Self.appStoreKeys.contains(key) { continue }
      child.removeValue(forKey: key)
    }
    return child
  }

  func redact(_ text: String, including secret: String? = nil) -> String {
    Self.redactText(text, values: sensitiveValues(including: secret))
  }

  func sensitiveValues(including secret: String? = nil) -> [String] {
    var raw = Self.sensitiveKeys.compactMap(value)
    if let secret, !secret.isEmpty { raw.append(secret) }
    var expanded: [String] = []
    for item in raw {
      expanded.append(item)
      if item.contains(where: \.isNewline) {
        for line in item.split(whereSeparator: \.isNewline) {
          let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
          if trimmed.count >= Self.minimumMultilineRedactionLength {
            expanded.append(trimmed)
          }
        }
      }
    }
    return Array(Set(expanded)).sorted { $0.count > $1.count }
  }

  static func redactText(_ text: String, values: [String]) -> String {
    values.reduce(text) { message, sensitive in
      message.replacingOccurrences(of: sensitive, with: "[redacted]")
    }
  }

  @discardableResult
  func run(
    _ executable: String,
    _ arguments: [String],
    redacting secret: String? = nil,
    input: String? = nil,
    stream: Bool = false
  ) throws -> String {
    let child = childEnvironment(executable, arguments)
    let command = Command(
      executable: executable,
      arguments: arguments,
      environment: child,
      input: input,
      stream: stream,
      sensitiveValues: sensitiveValues(including: secret)
    )
    let result: Shell.Result
    do {
      result = try execute(command)
    } catch {
      let message = redact("Could not run \(executable): \(error)", including: secret)
      log(message)
      throw Failure(message)
    }
    guard result.status == 0 else {
      let detail = redact(result.combined, including: secret)
      let message = "\(executable) exited \(result.status).\n\(detail)"
      log(message)
      throw Failure(message)
    }
    return result.stdout
  }

  func decode<Value: Decodable>(_ type: Value.Type, from response: String) throws -> Value {
    do {
      return try JSONDecoder().decode(type, from: Data(response.utf8))
    } catch {
      log(redact("Cannot decode the response.\n\(response)"))
      throw Failure("Expected a valid \(type) response.")
    }
  }

  // Keep passwords out of command traces and send authorization headers on standard input.
  private static func launch(_ command: Command) throws -> Shell.Result {
    Output.debug("ci: starting \(command.executable)")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [command.executable] + command.arguments
    process.environment = command.environment
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    let stdin = Pipe()
    if command.input != nil { process.standardInput = stdin }
    try process.run()
    let outForwarder =
      command.stream
      ? RedactingLineForwarder(sensitiveValues: command.sensitiveValues) : nil
    let errForwarder =
      command.stream
      ? RedactingLineForwarder(sensitiveValues: command.sensitiveValues) : nil
    let out = drain(stdout, forwarder: outForwarder)
    let err = drain(stderr, forwarder: errForwarder)
    if let input = command.input {
      try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
      try stdin.fileHandleForWriting.close()
    }
    let status = Shell.waitForDirectProcess(process, drains: [out, err])
    if let remainder = outForwarder?.flush(), !remainder.isEmpty {
      Output.forwardStandardError(remainder)
    }
    if let remainder = errForwarder?.flush(), !remainder.isEmpty {
      Output.forwardStandardError(remainder)
    }
    return Shell.Result(
      status: status,
      stdout: Output.decodeCapturedUTF8(out.snapshot()),
      stderr: Output.decodeCapturedUTF8(err.snapshot()))
  }

  private static func drain(_ pipe: Pipe, forwarder: RedactingLineForwarder?) -> ForwardingDrain {
    ForwardingDrain(
      handle: pipe.fileHandleForReading,
      capturing: true,
      onChunk: { data in
        if let output = forwarder?.append(data), !output.isEmpty {
          Output.forwardStandardError(output)
        }
      }, onCloseError: { Output.logError($0) })
  }
}
