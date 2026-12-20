//
//  Notarize.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-10.
//  Copyright © 2026, all rights reserved.
//
//  The one notarization channel. Credentials come from the App Store Connect
//  key trio (CI) or a notarytool keychain profile (local). Stapling follows
//  the artifact's shape: a dmg or pkg staples directly, a zip carrying .app
//  bundles is expanded, stapled, and rebuilt, and a zip of bare binaries
//  ships notarized without a staple because Gatekeeper fetches its ticket
//  online on first launch.
//

import Foundation

// MARK: - Notarize

public enum Notarize {
  /// How notarytool authenticates. The key trio wins over a profile so CI,
  /// which sets both kinds of variables, never depends on runner keychains.
  public enum Credentials: Equatable, Sendable {  // gitleaks:allow
    case keychainProfile(name: String)
    case keyFile(path: String, keyId: String, issuerId: String)
  }

  /// The decoded fields of `notarytool submit` and `notarytool wait` JSON output.
  struct SubmitResult: Decodable {
    let id: String?
    let status: String?
  }

  /// The `xcrun` runner and the retry delay that `submit` uses. Tests replace both.
  struct Dependencies: Sendable {
    var runTool: @Sendable (_ arguments: [String]) -> Shell.Result
    var pause: @Sendable (_ seconds: TimeInterval) -> Void

    static let live = Dependencies(
      runTool: { arguments in Shell.runForwardingAndCapturing("xcrun", arguments) },
      pause: { seconds in
        let tick = DispatchSemaphore(value: 0)
        _ = tick.wait(timeout: .now() + seconds)
      })
  }

  static let acceptedStatus = "Accepted"
  static let waitAttemptLimit = 5
  static let waitRetryDelaySeconds: TimeInterval = 5

  /// Resolve credentials from an environment snapshot, pure for tests. The
  /// base64 key is written by the caller, so this layer only sees a path.
  static func credentials(
    keyPath: String?,
    keyId: String,
    issuerId: String,
    profile: String
  ) -> Credentials? {
    if let keyPath, !keyPath.isEmpty, !keyId.isEmpty, !issuerId.isEmpty {
      return .keyFile(path: keyPath, keyId: keyId, issuerId: issuerId)
    }
    if !profile.isEmpty {
      return .keychainProfile(name: profile)
    }
    return nil
  }

  /// The notarytool authentication arguments, pure for tests.
  static func credentialArguments(
    _ credentials: Credentials  // gitleaks:allow
  ) -> [String] {
    switch credentials {
    case let .keyFile(path, keyId, issuerId):
      return ["--key", path, "--key-id", keyId, "--issuer", issuerId]
    case .keychainProfile(let name):
      return ["--keychain-profile", name]
    }
  }

  /// The notarytool submit arguments for one artifact, pure for tests. The
  /// command uploads the artifact and returns the submission ID without waiting.
  static func submitArguments(
    artifact: String,
    credentials: Credentials  // gitleaks:allow
  ) -> [String] {
    ["notarytool", "submit", artifact] + credentialArguments(credentials)
      + ["--output-format", "json"]
  }

  /// The notarytool wait arguments for one submission, pure for tests.
  static func waitArguments(
    submissionId: String,
    credentials: Credentials  // gitleaks:allow
  ) -> [String] {
    ["notarytool", "wait", submissionId] + credentialArguments(credentials)
      + ["--output-format", "json"]
  }

  /// Decode the base64 App Store Connect key, tolerating whitespace the way
  /// the shell `base64 --decode` this replaced did: a secret set with line
  /// wrapping or a trailing newline decodes identically to a clean one.
  static func decodeKeyBase64(_ text: String) -> Data? {
    // An all-invalid string decodes to empty Data under .ignoreUnknownCharacters on
    // some Foundation versions and to nil on others; a real .p8 key is never empty,
    // so treat an empty decode as undecodable for a consistent result across runners.
    guard
      let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
      !data.isEmpty
    else {
      return nil
    }
    return data
  }

  /// Decode the env credentials, materializing APPLE_NOTARY_KEY_BASE64 into a
  /// temp key file when present. A set-but-undecodable key fails loud with its
  /// own message, never the misleading no-credentials one. Returns nil with a
  /// loud error when neither mode is configured.
  static func resolveCredentialsFromEnvironment() -> Credentials? {
    var keyPath: String?
    let keyBase64 = Env.get("APPLE_NOTARY_KEY_BASE64")
    if !keyBase64.isEmpty {
      guard let keyData = decodeKeyBase64(keyBase64) else {
        Output.error(
          "notarize: APPLE_NOTARY_KEY_BASE64 is set but does not decode as base64; "
            + "re-set it from the .p8 key file")
        return nil
      }
      let path =
        NSTemporaryDirectory()
        + "swift-mk-notary-key-\(ProcessInfo.processInfo.processIdentifier).p8"
      FileManager.default.createFile(
        atPath: path, contents: keyData, attributes: [.posixPermissions: 0o600])
      keyPath = path
    }
    let resolved = credentials(
      keyPath: keyPath,
      keyId: Env.get("APPLE_NOTARY_KEY_ID"),
      issuerId: Env.get("APPLE_NOTARY_ISSUER_ID"),
      profile: Env.get("NOTARY_PROFILE")
    )
    if resolved == nil {
      Output.error(
        "notarize: no credentials; set APPLE_NOTARY_KEY_BASE64 + APPLE_NOTARY_KEY_ID + "
          + "APPLE_NOTARY_ISSUER_ID, or NOTARY_PROFILE for a notarytool keychain profile")
    }
    return resolved
  }

  /// Decode notarytool JSON output. Output that is not JSON decodes to nil.
  static func decodeToolOutput(_ stdout: String) -> SubmitResult? {
    do {
      return try JSONDecoder().decode(SubmitResult.self, from: Data(stdout.utf8))
    } catch {
      Output.error("notarize: notarytool output was not JSON: \(error)")
      return nil
    }
  }

  /// Wait for the verdict of one submission. A wait that ends without a status
  /// did not get an answer from the notary service, and the next attempt asks
  /// again for the same submission. Returns the reported status, or an empty
  /// string when every attempt ended without one.
  static func waitForVerdict(
    submissionId: String,
    credentials: Credentials,  // gitleaks:allow
    dependencies: Dependencies
  ) -> String {
    let arguments = waitArguments(
      submissionId: submissionId,
      credentials: credentials)  // gitleaks:allow
    for attempt in 1...waitAttemptLimit {
      let result = dependencies.runTool(arguments)
      if let status = decodeToolOutput(result.stdout)?.status, !status.isEmpty {
        return status
      }
      Output.error(
        "notarize: wait for \(submissionId) ended without a status "
          + "(attempt \(attempt) of \(waitAttemptLimit), exit status \(result.status))")
      if attempt < waitAttemptLimit {
        dependencies.pause(waitRetryDelaySeconds)
      }
    }
    return ""
  }

  /// Upload one artifact, then wait for the verdict. On anything but Accepted,
  /// print the notary log, which states the cause.
  static func submit(
    artifact: String,
    credentials: Credentials,  // gitleaks:allow
    dependencies: Dependencies = .live
  ) -> Bool {
    Output.log("notarize: submitting \(artifact)")
    let upload = dependencies.runTool(
      submitArguments(artifact: artifact, credentials: credentials))  // gitleaks:allow
    guard
      upload.status == 0,
      let submissionId = decodeToolOutput(upload.stdout)?.id,
      !submissionId.isEmpty
    else {
      Output.error("notarize: \(artifact) upload failed (exit status \(upload.status))")
      return false
    }
    let status = waitForVerdict(
      submissionId: submissionId,
      credentials: credentials,  // gitleaks:allow
      dependencies: dependencies)
    if status == acceptedStatus {
      Output.log("notarize: \(artifact) Accepted")
      return true
    }
    Output.error(
      "notarize: \(artifact) was not accepted (status: \(status.isEmpty ? "unknown" : status))")
    _ = dependencies.runTool(
      ["notarytool", "log", submissionId] + credentialArguments(credentials))  // gitleaks:allow
    return false
  }

  /// Whether a path staples directly, by extension. Zips never staple in
  /// place; bundles inside them might.
  static func staplesDirectly(_ artifact: String) -> Bool {
    !artifact.hasSuffix(".zip")
  }

  /// Staple an artifact by shape. A zip is expanded, every contained .app is
  /// stapled, and the zip is rebuilt; a zip with no .app ships as-is.
  static func staple(artifact: String) -> Bool {
    if staplesDirectly(artifact) {
      let result = Shell.runForwardingAndCapturing(
        "xcrun", ["stapler", "staple", artifact])
      guard result.status == 0 else {
        Output.error("notarize: stapler failed for \(artifact)")
        return false
      }
      return true
    }
    let expandDir = NSTemporaryDirectory() + "swift-mk-staple-\(UUID().uuidString)"
    defer {
      do {
        try FileManager.default.removeItem(atPath: expandDir)
      } catch {
        Output.error("notarize: could not remove temp dir \(expandDir): \(error)")
      }
    }
    guard
      Shell.runForwardingOutput("ditto", ["-x", "-k", artifact, expandDir]) == 0
    else {
      Output.error("notarize: could not expand \(artifact) for stapling")
      return false
    }
    let apps = appBundles(under: expandDir)
    guard !apps.isEmpty else {
      Output.log("notarize: \(artifact) carries no .app to staple; the ticket is online-only")
      return true
    }
    for app in apps {
      let result = Shell.runForwardingAndCapturing(
        "xcrun", ["stapler", "staple", app])
      guard result.status == 0 else {
        Output.error("notarize: stapler failed for \(app)")
        return false
      }
    }
    do {
      try FileManager.default.removeItem(atPath: artifact)
    } catch {
      Output.error("notarize: could not replace \(artifact): \(error)")
      return false
    }
    guard
      Shell.runForwardingOutput("ditto", ["-c", "-k", expandDir, artifact]) == 0
    else {
      Output.error("notarize: could not rebuild \(artifact) after stapling")
      return false
    }
    Output.log("notarize: stapled \(apps.count) app bundle(s) inside \(artifact)")
    return true
  }

  /// Directory entries, with an unreadable directory contributing nothing.
  private static func directoryEntries(of path: String, with fileManager: FileManager) -> [String] {
    do {
      return try fileManager.contentsOfDirectory(atPath: path)
    } catch {
      return []
    }
  }

  /// Top-two-level .app bundles inside an expanded zip, matching the layouts
  /// ditto produces with and without --keepParent.
  static func appBundles(under directory: String) -> [String] {
    let fileManager = FileManager.default
    var found: [String] = []
    let firstLevel = directoryEntries(of: directory, with: fileManager)
    for entry in firstLevel {
      let path = directory + "/" + entry
      if entry.hasSuffix(".app") {
        found.append(path)
        continue
      }
      let secondLevel = directoryEntries(of: path, with: fileManager)
      for inner in secondLevel where inner.hasSuffix(".app") {
        found.append(path + "/" + inner)
      }
    }
    return found.sorted()
  }

  /// Notarize and staple every artifact. Parallelizes across multiple
  /// artifacts and reports failures in deterministic input order.
  public static func run(paths: [String]) -> Bool {
    guard !paths.isEmpty else {
      Output.error("notarize: no artifacts given")
      return false
    }
    guard let credentials = resolveCredentialsFromEnvironment() else {  // gitleaks:allow
      return false
    }
    for path in paths {
      guard FileManager.default.fileExists(atPath: path) else {
        Output.error("notarize: missing artifact \(path)")
        return false
      }
    }
    do {
      try notarizeArtifacts(paths: paths) { path in
        try processArtifact(path, credentials: credentials)  // gitleaks:allow
      }
      return true
    } catch {
      Output.error("notarize: artifact batch failed: \(error)")
      return false
    }
  }
}

// MARK: - Concurrent notarization

extension Notarize {
  enum ArtifactFailure: Error, Equatable, Sendable {
    case submissionFailed(String)
    case stapleFailed(String)
  }

  private final class FailureSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [Error?]

    init(count: Int) {
      errors = [Error?](repeating: nil, count: count)
    }

    func record(_ error: Error, at index: Int) {
      lock.lock()
      errors[index] = error
      lock.unlock()
    }

    var firstError: Error? {
      lock.lock()
      defer { lock.unlock() }
      for error in errors {
        if let error {
          return error
        }
      }
      return nil
    }
  }

  static func processArtifact(
    _ path: String,
    credentials: Credentials  // gitleaks:allow
  ) throws {
    guard submit(artifact: path, credentials: credentials) else {  // gitleaks:allow
      throw ArtifactFailure.submissionFailed(path)
    }
    guard staple(artifact: path) else {
      throw ArtifactFailure.stapleFailed(path)
    }
  }

  /// Executes `worker` concurrently across `paths`, collecting outcomes and
  /// throwing the lowest-index error so multi-artifact error reporting stays deterministic.
  static func notarizeArtifacts(
    paths: [String],
    worker: @Sendable (String) throws -> Void
  ) throws {
    let failures = FailureSlots(count: paths.count)
    withoutActuallyEscaping(worker) { escapingWorker in
      DispatchQueue.concurrentPerform(iterations: paths.count) { index in
        if case .failure(let error) = Result(catching: { try escapingWorker(paths[index]) }) {
          failures.record(error, at: index)
        }
      }
    }
    if let firstError = failures.firstError {
      throw firstError
    }
  }
}
