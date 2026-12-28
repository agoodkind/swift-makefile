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
    var values = Self.sensitiveKeys.compactMap(value)
    if let secret, !secret.isEmpty { values.append(secret) }
    return values.sorted { $0.count > $1.count }.reduce(text) { message, sensitive in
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
    let forward = stream && !Self.sensitiveKeys.contains { child[$0] != nil }
    let command = Command(
      executable: executable,
      arguments: arguments,
      environment: child,
      input: input,
      stream: forward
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
    if stream, !forward, !result.combined.isEmpty {
      log(redact(result.combined, including: secret))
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
    let out = drain(stdout, stream: command.stream)
    let err = drain(stderr, stream: command.stream)
    if let input = command.input {
      try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
      try stdin.fileHandleForWriting.close()
    }
    let status = Shell.waitForDirectProcess(process, drains: [out, err])
    return Shell.Result(
      status: status,
      stdout: Output.decodeCapturedUTF8(out.snapshot()),
      stderr: Output.decodeCapturedUTF8(err.snapshot()))
  }

  private static func drain(_ pipe: Pipe, stream: Bool) -> ForwardingDrain {
    ForwardingDrain(
      handle: pipe.fileHandleForReading,
      capturing: true,
      onChunk: { data in
        if stream { Output.forwardStandardError(data) }
      }, onCloseError: { Output.logError($0) })
  }
}
