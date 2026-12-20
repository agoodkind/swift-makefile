//
//  Shell.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-25.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import SwiftMkPipe

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// MARK: - Shell

/// Run external programs and capture their output.
public enum Shell {
  /// Exit status used when a program cannot be launched, matching the shell
  /// convention for "command not found". Internal so the process-group spawn in
  /// `Shell+ProcessGroup.swift` reports the same launch-failure status.
  static let launchFailureStatus: Int32 = 127

  /// Log sink handed to every drain so a read-handle close failure surfaces through the
  /// same channel as the rest of Shell. The drain writes nowhere itself, so Shell owns
  /// the wording.
  static let drainCloseErrorLog: @Sendable (String) -> Void = { message in
    Output.error("Shell: \(message)")
  }

  /// Number of launch attempts before a spawn failure is treated as terminal.
  private static let maxLaunchAttempts = 5
  /// The live trace/span keys re-applied over a child's environment overrides so a
  /// subprocess joins the run trace, driven from the one Correlation.environmentKeys
  /// list the test suites also share.
  private static let traceEnvironmentKeys = Correlation.environmentKeys

  /// Build and start a process, retrying a spurious launch failure with a fresh
  /// `Process` each attempt. An `NSTask` cannot be relaunched (a second `run()`
  /// raises an uncaught `NSException`), so each retry builds a new instance through
  /// `makeProcess`. Foundation occasionally fails `run()` with a transient POSIX
  /// error (ENOTDIR, EFAULT, or EAGAIN) when many launches race, which a parallel
  /// test suite reproduces by issuing dozens of concurrent `Process.run()` calls at
  /// once. Every executable here is a valid absolute path (`/usr/bin/env` or
  /// `/bin/sh`), so a throw is never a wrong path, only a transient spawn-layer
  /// race; a bounded retry clears it without masking a real failure. Returns the
  /// started process, or nil with `launchError` set when every attempt failed.
  private static func startWithRetry(
    _ makeProcess: () -> Process, launchError: inout Error?
  ) -> Process? {
    for attempt in 1...maxLaunchAttempts {
      let process = makeProcess()
      do {
        try process.run()
        return process
      } catch {
        launchError = error
        Output.debug(
          "Shell: launch attempt \(attempt)/\(maxLaunchAttempts) failed, retrying: \(error)")
        continue
      }
    }
    return nil
  }

  /// The child environment for a spawned process: nil to inherit the parent
  /// environment unchanged, or the parent merged with `overrides`. Internal so the
  /// process-group spawn in `Shell+ProcessGroup.swift` builds the same environment.
  static func childEnvironment(_ overrides: [String: String]) -> [String: String]? {
    guard !overrides.isEmpty else {
      return nil
    }
    var merged = ProcessInfo.processInfo.environment
    for (key, value) in overrides {
      merged[key] = value
    }
    for key in traceEnvironmentKeys {
      let value = Env.get(key)
      if !value.isEmpty {
        merged[key] = value
      }
    }
    return merged
  }

  public struct Result: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    /// stdout followed by stderr, matching `swift_mk_run_capture`.
    public var combined: String { stdout + stderr }
  }

  public struct StreamingResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let timedOut: Bool
  }

  /// Run a program found on PATH (or an absolute path) with arguments. An
  /// empty `environment` inherits the current process environment unchanged.
  @discardableResult
  public static func run(
    _ executable: String,
    _ arguments: [String] = [],
    environment: [String: String] = [:]
  ) -> Result {
    Output.debug("Shell.run \(executable) \(arguments.joined(separator: " "))")
    var launchError: Error?
    let started = startWithRetry(
      {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [executable] + arguments
        if let childEnv = childEnvironment(environment) {
          process.environment = childEnv
        }
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        return process
      }, launchError: &launchError)
    guard let process = started,
      let outPipe = process.standardOutput as? Pipe,
      let errPipe = process.standardError as? Pipe
    else {
      let message = launchError.map { "\($0)" } ?? "Shell.run: launch failed"
      return Result(status: launchFailureStatus, stdout: "", stderr: "\(message)\n")
    }
    // Drain stdout and stderr concurrently. A pipe's kernel buffer is bounded
    // (about 64 KB on macOS), so reading one stream to EOF before the other
    // deadlocks when the child fills the unread pipe before it closes the one
    // being read: the child blocks in write() while this process blocks in
    // read(). Reading both as bytes arrive keeps either stream from blocking.
    // Capture-only drains have no sink, so completion is pure end of file, bounded
    // by the child's exit plus the grace in `waitForDirectProcess`.
    let outDrain = ForwardingDrain(
      handle: outPipe.fileHandleForReading, capturing: true, onCloseError: drainCloseErrorLog)
    let errDrain = ForwardingDrain(
      handle: errPipe.fileHandleForReading, capturing: true, onCloseError: drainCloseErrorLog)
    let status = waitForDirectProcess(process, drains: [outDrain, errDrain])
    return Result(
      status: status,
      stdout: Output.decodeCapturedUTF8(outDrain.snapshot()),
      stderr: Output.decodeCapturedUTF8(errDrain.snapshot())
    )
  }

  /// Run a program, capturing stdout in full while forwarding stderr live.
  @discardableResult
  public static func runStreamingStderr(
    _ executable: String,
    _ arguments: [String] = [],
    environment: [String: String] = [:],
    timeoutSeconds: Double = 0
  ) -> StreamingResult {
    Output.debug("Shell.runStreamingStderr \(executable) \(arguments.joined(separator: " "))")
    // Spawn the child in its OWN process group (see spawnStreamingProcessGroup)
    // so a timeout can kill the whole tree with kill(-pid, ...) instead of only
    // the direct child. A single SIGTERM to the child left grandchildren, or a
    // child that ignored SIGTERM, running until an outer force-kill orphaned
    // them to launchd as runaways.
    var spawned: SpawnedStreamingProcess?
    for attempt in 1...maxLaunchAttempts {
      if let candidate = spawnStreamingProcessGroup(executable, arguments, environment: environment)
      {
        spawned = candidate
        break
      }
      Output.debug(
        "Shell.runStreamingStderr: spawn attempt \(attempt)/\(maxLaunchAttempts) failed, retrying")
    }
    guard let spawned else {
      return StreamingResult(status: launchFailureStatus, stdout: "", timedOut: false)
    }

    let group = DispatchGroup()
    let outDrain = ForwardingDrain(
      handle: spawned.standardOutput.fileHandleForReading,
      capturing: true,
      sharedGroup: group,
      onCloseError: drainCloseErrorLog)
    let errDrain = ForwardingDrain(
      handle: spawned.standardError.fileHandleForReading,
      onChunk: { chunk in FileHandle.standardError.write(chunk) },
      sharedGroup: group,
      onCloseError: drainCloseErrorLog)
    var timedOut = false
    let status: Int32
    if timeoutSeconds > 0 {
      // Bound the whole child, not just the pipes. Waiting only on the drain group lets a
      // child that closes stdout and stderr but then hangs slip past the timeout, because
      // the pipes hit EOF at once while the process keeps running. reapOrTerminate bounds
      // the child's exit by the deadline through a single background waitpid, and on a
      // deadline it kills the group and lets that same reaper collect the status, so the
      // pid is waited on exactly once.
      let outcome = reapOrTerminate(
        spawned, drainGroup: group, deadline: .now() + timeoutSeconds)
      status = outcome.status
      timedOut = outcome.timedOut
    } else {
      // No-timeout contract: run until the child exits. Reap first (bounded by the child
      // terminating), then bound the post-exit drain flush so a descendant holding the pipe
      // or a stalled forwarder cannot hang the caller.
      status = reapProcessBlocking(spawned.processIdentifier)
      _ = group.wait(timeout: .now() + .milliseconds(forwardingDrainGraceMilliseconds))
    }
    // Fence both drains before returning, so no queued forwarder write reaches the live
    // standard-error handle after this call returns. Idempotent, and a no-op on the clean
    // path where the drains already completed.
    outDrain.detach()
    errDrain.detach()
    return StreamingResult(
      status: status,
      stdout: Output.decodeCapturedUTF8(outDrain.snapshot()),
      timedOut: timedOut
    )
  }

  /// Run a command string through `/bin/sh -c`. An empty `environment` inherits the
  /// current process environment unchanged; a non-empty one is merged over it.
  @discardableResult
  public static func sh(_ command: String, environment: [String: String] = [:]) -> Result {
    run("/bin/sh", ["-c", command], environment: environment)
  }

  /// Run a program and forward its stdout and stderr to this process's streams,
  /// returning only the exit status. Use this for long, streaming subprocesses
  /// such as a build or test run, where the child's output must reach the user
  /// live rather than being captured and discarded.
  @discardableResult
  public static func runForwardingOutput(
    _ executable: String,
    _ arguments: [String] = [],
    environment: [String: String] = [:]
  ) -> Int32 {
    Output.debug("Shell.runForwardingOutput \(executable) \(arguments.joined(separator: " "))")
    let activity = CompilerActivity(
      executable: executable, arguments: arguments, environment: environment)
    defer { activity?.finish() }
    var launchError: Error?
    let started = startWithRetry(
      {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [executable] + arguments
        if let childEnv = childEnvironment(environment) {
          process.environment = childEnv
        }
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        return process
      }, launchError: &launchError)
    guard let process = started,
      let outPipe = process.standardOutput as? Pipe,
      let errPipe = process.standardError as? Pipe
    else {
      let message = launchError.map { "\($0)" } ?? "Shell.runForwardingOutput: launch failed"
      Output.forwardStandardError(Data("\(message)\n".utf8))
      return launchFailureStatus
    }
    let outDrain = ForwardingDrain(
      handle: outPipe.fileHandleForReading,
      onChunk: { chunk in Output.forwardStandardOutput(activity?.output(chunk) ?? chunk) },
      onCloseError: drainCloseErrorLog)
    let errDrain = ForwardingDrain(
      handle: errPipe.fileHandleForReading,
      onChunk: { chunk in Output.forwardStandardError(activity?.errors(chunk) ?? chunk) },
      onCloseError: drainCloseErrorLog)
    return waitForDirectProcess(process, drains: [outDrain, errDrain])
  }

  /// Run a program forwarding its stdout and stderr live to this process's streams
  /// while also capturing them, returning the full `Result`. Use when a streaming
  /// subprocess must show its output live AND the caller needs to inspect that output
  /// afterward, such as detecting a cache-corruption signature in a dependency
  /// resolve. `runForwardingOutput` forwards but returns only the status, and
  /// `runStreamingStderr` captures only stdout, so neither can both stream and be
  /// inspected. An empty `environment` inherits the current process environment
  /// unchanged; a non-empty one is merged over it.
  @discardableResult
  public static func runForwardingAndCapturing(
    _ executable: String,
    _ arguments: [String] = [],
    environment: [String: String] = [:]
  ) -> Result {
    Output.debug(
      "Shell.runForwardingAndCapturing \(executable) \(arguments.joined(separator: " "))")
    var launchError: Error?
    let started = startWithRetry(
      {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [executable] + arguments
        if let childEnv = childEnvironment(environment) {
          process.environment = childEnv
        }
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        return process
      }, launchError: &launchError)
    guard let process = started,
      let outPipe = process.standardOutput as? Pipe,
      let errPipe = process.standardError as? Pipe
    else {
      let message = launchError.map { "\($0)" } ?? "Shell.runForwardingAndCapturing: launch failed"
      let errorOutput = "\(message)\n"
      Output.forwardStandardError(Data(errorOutput.utf8))
      return Result(status: launchFailureStatus, stdout: "", stderr: errorOutput)
    }
    // Forward each chunk live to the matching stream while retaining it, so the
    // user sees resolve output as it happens and the caller can still grep the
    // combined text. Both streams are drained concurrently for the same
    // pipe-buffer-deadlock reason documented on `run`.
    let outDrain = ForwardingDrain(
      handle: outPipe.fileHandleForReading,
      capturing: true,
      onChunk: { chunk in Output.forwardStandardOutput(chunk) },
      onCloseError: drainCloseErrorLog)
    let errDrain = ForwardingDrain(
      handle: errPipe.fileHandleForReading,
      capturing: true,
      onChunk: { chunk in Output.forwardStandardError(chunk) },
      onCloseError: drainCloseErrorLog)
    let status = waitForDirectProcess(process, drains: [outDrain, errDrain])
    return Result(
      status: status,
      stdout: Output.decodeCapturedUTF8(outDrain.snapshot()),
      stderr: Output.decodeCapturedUTF8(errDrain.snapshot())
    )
  }

  /// Run a program writing its combined stdout and stderr to a file, returning the
  /// exit status. Use when a later step reads the full output from disk, such as the
  /// swiftlint analyze compiler-log build that feeds `swiftlint analyze`. An empty
  /// `environment` inherits the current process environment unchanged; a non-empty
  /// one is merged over it.
  @discardableResult
  public static func runWritingOutput(
    _ executable: String,
    _ arguments: [String],
    toFile path: String,
    environment: [String: String] = [:]
  ) -> Int32 {
    Output.debug("Shell.runWritingOutput \(executable) \(arguments.joined(separator: " "))")
    guard FileManager.default.createFile(atPath: path, contents: nil) else {
      FileHandle.standardError.write(
        Data("Shell.runWritingOutput: cannot create \(path)\n".utf8))
      return launchFailureStatus
    }
    let outputFile: FileHandle
    do {
      outputFile = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    } catch {
      FileHandle.standardError.write(Data("Shell.runWritingOutput: \(error)\n".utf8))
      return launchFailureStatus
    }
    defer {
      do {
        try outputFile.close()
      } catch {
        Output.error("Shell.runWritingOutput: failed closing \(path): \(error)")
      }
    }
    var launchError: Error?
    let started = startWithRetry(
      {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [executable] + arguments
        if let childEnv = childEnvironment(environment) {
          process.environment = childEnv
        }
        process.standardOutput = outputFile
        process.standardError = outputFile
        return process
      }, launchError: &launchError)
    guard let process = started else {
      let message = launchError.map { "\($0)" } ?? "launch failed"
      FileHandle.standardError.write(Data("Shell.runWritingOutput: \(message)\n".utf8))
      return launchFailureStatus
    }
    process.waitUntilExit()
    return process.terminationStatus
  }
}

// MARK: - Shell Forwarding Streaming

extension Shell {
  public struct ForwardingStreamingResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    /// stdout followed by stderr, matching `swift_mk_run_capture`.
    public var combined: String { stdout + stderr }
  }

  /// Run a program forwarding stdout and stderr live while capturing both streams,
  /// with an optional timeout that terminates and reaps the child's process group.
  @discardableResult
  public static func runForwardingAndCapturingStreaming(
    _ executable: String,
    _ arguments: [String] = [],
    environment: [String: String] = [:],
    timeoutSeconds: Double = 0
  ) -> ForwardingStreamingResult {
    runForwardingAndCapturingStreaming(
      executable,
      arguments,
      forwardingStandardOutput: .standardOutput,
      forwardingStandardError: .standardError,
      environment: environment,
      timeoutSeconds: timeoutSeconds)
  }

  static func runForwardingAndCapturingStreaming(
    _ executable: String,
    _ arguments: [String],
    forwardingStandardOutput: FileHandle,
    forwardingStandardError: FileHandle,
    environment: [String: String] = [:],
    timeoutSeconds: Double = 0
  ) -> ForwardingStreamingResult {
    Output.debug(
      "Shell.runForwardingAndCapturingStreaming \(executable) "
        + arguments.joined(separator: " "))
    var spawned: SpawnedStreamingProcess?
    for attempt in 1...maxLaunchAttempts {
      if let candidate = spawnStreamingProcessGroup(executable, arguments, environment: environment)
      {
        spawned = candidate
        break
      }
      Output.debug(
        "Shell.runForwardingAndCapturingStreaming: spawn attempt "
          + "\(attempt)/\(maxLaunchAttempts) failed, retrying")
    }
    guard let spawned else {
      return ForwardingStreamingResult(
        status: launchFailureStatus,
        stdout: "",
        stderr: "",
        timedOut: false)
    }

    // Drain both pipes concurrently, forwarding each chunk to its matching stream
    // while retaining the bytes for diagnosis after the process exits. The reader
    // captures and hands off to a forwarder queue, so a slow forwarding sink cannot
    // stall the reader or the completion signal.
    let group = DispatchGroup()
    let outDrain = ForwardingDrain(
      handle: spawned.standardOutput.fileHandleForReading,
      capturing: true,
      onChunk: { chunk in forwardingStandardOutput.write(chunk) },
      sharedGroup: group,
      onCloseError: drainCloseErrorLog)
    let errDrain = ForwardingDrain(
      handle: spawned.standardError.fileHandleForReading,
      capturing: true,
      onChunk: { chunk in forwardingStandardError.write(chunk) },
      sharedGroup: group,
      onCloseError: drainCloseErrorLog)
    let outcome: (status: Int32, timedOut: Bool)
    if timeoutSeconds > 0 {
      outcome = reapOrTerminate(
        spawned, drainGroup: group, deadline: .now() + timeoutSeconds)
    } else {
      // No-timeout contract: stream until the child exits. Reap first (bounded by the child
      // terminating), then bound the post-exit drain flush.
      let status = reapProcessBlocking(spawned.processIdentifier)
      _ = group.wait(timeout: .now() + .milliseconds(forwardingDrainGraceMilliseconds))
      outcome = (status, false)
    }
    // Fence both drains before returning, so no queued forwarder write reaches the
    // caller-owned forwarding handles after this call returns.
    outDrain.detach()
    errDrain.detach()
    return ForwardingStreamingResult(
      status: outcome.status,
      stdout: Output.decodeCapturedUTF8(outDrain.snapshot()),
      stderr: Output.decodeCapturedUTF8(errDrain.snapshot()),
      timedOut: outcome.timedOut
    )
  }
}
