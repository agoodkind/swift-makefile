//
//  NotarizeTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - NotarizeTests

enum NotarizeTests {}

@Test
func keyTrioWinsOverProfile() {
  let resolved = Notarize.credentials(
    keyPath: "/tmp/key.p8",
    keyId: "KEYID",
    issuerId: "ISSUER",
    profile: "local-profile")
  #expect(resolved == .keyFile(path: "/tmp/key.p8", keyId: "KEYID", issuerId: "ISSUER"))
}

@Test
func profileUsedWhenTrioIncomplete() {
  let resolved = Notarize.credentials(
    keyPath: "/tmp/key.p8",
    keyId: "",
    issuerId: "ISSUER",
    profile: "local-profile")
  #expect(resolved == .keychainProfile(name: "local-profile"))
}

@Test
func missingCredentialsResolveToNil() {
  let resolved = Notarize.credentials(keyPath: nil, keyId: "", issuerId: "", profile: "")
  #expect(resolved == nil)
}

@Test
func submitArgumentsForKeyFile() {
  let arguments = Notarize.submitArguments(
    artifact: "/tmp/App.dmg",
    credentials: .keyFile(path: "/tmp/key.p8", keyId: "K", issuerId: "I"))  // gitleaks:allow
  #expect(
    arguments == [
      "notarytool", "submit", "/tmp/App.dmg",
      "--key", "/tmp/key.p8", "--key-id", "K", "--issuer", "I",
      "--output-format", "json",
    ])
}

@Test
func submitArgumentsForProfile() {
  let arguments = Notarize.submitArguments(
    artifact: "/tmp/lmd.zip",
    credentials: .keychainProfile(name: "notary"))  // gitleaks:allow
  #expect(
    arguments == [
      "notarytool", "submit", "/tmp/lmd.zip",
      "--keychain-profile", "notary",
      "--output-format", "json",
    ])
}

@Test
func waitArgumentsForProfile() {
  let arguments = Notarize.waitArguments(
    submissionId: "submission-1",
    credentials: .keychainProfile(name: "notary"))  // gitleaks:allow
  #expect(
    arguments == [
      "notarytool", "wait", "submission-1",
      "--keychain-profile", "notary",
      "--output-format", "json",
    ])
}

@Test
func keyBase64DecodesDespiteWrappingAndTrailingNewline() {
  let cleanBytes = Notarize.decodeKeyBase64("dGVzdC1rZXktY29udGVudA==")
  let wrapped = Notarize.decodeKeyBase64("dGVzdC1rZXkt\nY29udGVudA==\n")
  let leadingSpace = Notarize.decodeKeyBase64(" dGVzdC1rZXktY29udGVudA==")
  let crlf = Notarize.decodeKeyBase64("dGVzdC1rZXktY29udGVudA==\r\n")

  #expect(cleanBytes == Data("test-key-content".utf8))
  #expect(wrapped == cleanBytes)
  #expect(leadingSpace == cleanBytes)
  #expect(crlf == cleanBytes)
}

@Test
func keyBase64StaysUndecodableForMalformedInput() {
  #expect(Notarize.decodeKeyBase64("abc") == nil)
  #expect(Notarize.decodeKeyBase64("%%%") == nil)
}

@Test
func zipsNeverStapleDirectly() {
  #expect(Notarize.staplesDirectly("/tmp/App.dmg") == true)
  #expect(Notarize.staplesDirectly("/tmp/App.pkg") == true)
  #expect(Notarize.staplesDirectly("/tmp/binaries.zip") == false)
}

@Test
func appBundlesFoundAtTwoLevels() throws {
  let root = NSTemporaryDirectory() + "notarize-test-\(UUID().uuidString)"
  let fileManager = FileManager.default
  try fileManager.createDirectory(atPath: root + "/Top.app", withIntermediateDirectories: true)
  try fileManager.createDirectory(
    atPath: root + "/Nested/Inner.app", withIntermediateDirectories: true)
  let found = Notarize.appBundles(under: root)
  #expect(found == [root + "/Nested/Inner.app", root + "/Top.app"])
  try fileManager.removeItem(atPath: root)
}

// MARK: - NotarizeEnvironmentTests

/// Env-path regression for the smc-fan release failure: a whitespace-wrapped
/// APPLE_NOTARY_KEY_BASE64 (what `base64 --decode` used to accept) must
/// resolve key-trio credentials, and a malformed one must resolve nil.
@Suite(.serialized)
enum NotarizeEnvironmentTests {
  private static let environmentKeys = [
    "APPLE_NOTARY_KEY_BASE64", "APPLE_NOTARY_KEY_ID", "APPLE_NOTARY_ISSUER_ID",
    "NOTARY_PROFILE",
  ]

  private static func withTrioEnvironment(
    keyBase64: String, body: () -> Void
  ) {
    var saved: [String: String?] = [:]
    for key in environmentKeys {
      saved[key] = getenv(key).map { String(cString: $0) }
    }
    defer {
      for key in environmentKeys {
        if let value = saved[key], let value {
          setenv(key, value, 1)
        } else {
          unsetenv(key)
        }
      }
    }
    setenv("APPLE_NOTARY_KEY_BASE64", keyBase64, 1)
    setenv("APPLE_NOTARY_KEY_ID", "KEYID", 1)
    setenv("APPLE_NOTARY_ISSUER_ID", "ISSUER", 1)
    unsetenv("NOTARY_PROFILE")
    body()
  }

  @Test
  static func wrappedKeyResolvesKeyFileCredentialsFromEnvironment() {
    withTrioEnvironment(keyBase64: "dGVzdC1rZXkt\nY29udGVudA==\n") {
      let resolved = Notarize.resolveCredentialsFromEnvironment()
      guard case let .keyFile(path, keyId, issuerId) = resolved else {
        Issue.record("expected keyFile credentials, got \(String(describing: resolved))")
        return
      }
      #expect(keyId == "KEYID")
      #expect(issuerId == "ISSUER")
      let written = FileManager.default.contents(atPath: path)
      #expect(written == Data("test-key-content".utf8))
    }
  }

  @Test
  static func malformedKeyResolvesNilNotProfileFallback() {
    withTrioEnvironment(keyBase64: "%%%") {
      #expect(Notarize.resolveCredentialsFromEnvironment() == nil)
    }
  }
}

// MARK: - NotarizeSubmitTests

enum NotarizeSubmitTests {
  /// A fake `xcrun` that answers `notarytool wait` from a fixed list and
  /// records every subcommand and every retry delay.
  private final class FakeNotarytool: @unchecked Sendable {
    private let lock = NSLock()
    private var remainingWaitOutputs: [String]
    private var recordedSubcommands: [String] = []
    private var recordedPauses: [TimeInterval] = []

    init(waitOutputs: [String]) {
      remainingWaitOutputs = waitOutputs
    }

    var subcommands: [String] {
      lock.lock()
      defer { lock.unlock() }
      return recordedSubcommands
    }

    var pauses: [TimeInterval] {
      lock.lock()
      defer { lock.unlock() }
      return recordedPauses
    }

    var dependencies: Notarize.Dependencies {
      Notarize.Dependencies(
        runTool: { arguments in self.run(arguments) },
        pause: { seconds in self.recordPause(seconds) })
    }

    private func run(_ arguments: [String]) -> Shell.Result {
      lock.lock()
      defer { lock.unlock() }
      let subcommand = arguments[1]
      recordedSubcommands.append(subcommand)
      switch subcommand {
      case "submit":
        return Shell.Result(status: 0, stdout: #"{"id":"submission-1"}"#, stderr: "")
      case "wait":
        let output = remainingWaitOutputs.isEmpty ? "" : remainingWaitOutputs.removeFirst()
        let waitStatus: Int32 = output.isEmpty ? 1 : 0
        return Shell.Result(status: waitStatus, stdout: output, stderr: "")
      default:
        return Shell.Result(status: 0, stdout: "", stderr: "")
      }
    }

    private func recordPause(_ seconds: TimeInterval) {
      lock.lock()
      recordedPauses.append(seconds)
      lock.unlock()
    }
  }

  private static func submitArtifact(using tool: FakeNotarytool) -> Bool {
    Notarize.submit(
      artifact: "/tmp/App.dmg",
      credentials: .keychainProfile(name: "notary"),  // gitleaks:allow
      dependencies: tool.dependencies)
  }

  @Test
  static func waitWithoutAStatusRunsAgainForTheSameSubmission() {
    let tool = FakeNotarytool(waitOutputs: [
      "", #"{"id":"submission-1","status":"Accepted"}"#,
    ])

    let accepted = submitArtifact(using: tool)

    #expect(accepted)
    #expect(tool.subcommands == ["submit", "wait", "wait"])
    #expect(tool.pauses == [Notarize.waitRetryDelaySeconds])
  }

  @Test
  static func rejectedVerdictFailsWithoutAnotherWait() {
    let tool = FakeNotarytool(waitOutputs: [#"{"id":"submission-1","status":"Invalid"}"#])

    let accepted = submitArtifact(using: tool)

    #expect(!accepted)
    #expect(tool.subcommands == ["submit", "wait", "log"])
    #expect(tool.pauses.isEmpty)
  }

  @Test
  static func waitStopsAtTheAttemptLimit() {
    let tool = FakeNotarytool(waitOutputs: [])

    let accepted = submitArtifact(using: tool)

    #expect(!accepted)
    let waitCount = tool.subcommands.filter { $0 == "wait" }.count
    #expect(waitCount == Notarize.waitAttemptLimit)
    #expect(tool.pauses.count == Notarize.waitAttemptLimit - 1)
  }
}

// MARK: - NotarizeConcurrencyTests

enum NotarizeConcurrencyTests {
  private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var activeCount = 0
    private var recordedMaxActiveCount = 0
    private var recordedCompletedPaths: [String] = []

    var maxActiveCount: Int {
      lock.lock()
      defer { lock.unlock() }
      return recordedMaxActiveCount
    }

    var completedPaths: [String] {
      lock.lock()
      defer { lock.unlock() }
      return recordedCompletedPaths
    }

    func enter() {
      lock.lock()
      activeCount += 1
      if activeCount > recordedMaxActiveCount {
        recordedMaxActiveCount = activeCount
      }
      lock.unlock()
    }

    func leave(path: String) {
      lock.lock()
      activeCount -= 1
      recordedCompletedPaths.append(path)
      lock.unlock()
    }
  }

  @Test
  static func multipleArtifactsExecuteConcurrently() throws {
    let tracker = ConcurrencyTracker()
    let paths = ["/tmp/App-arm64.dmg", "/tmp/App-x86_64.dmg", "/tmp/App-universal.dmg"]

    try Notarize.notarizeArtifacts(paths: paths) { path in
      tracker.enter()
      Thread.sleep(forTimeInterval: 0.08)
      tracker.leave(path: path)
    }

    #expect(tracker.maxActiveCount >= 2)
    #expect(Set(tracker.completedPaths) == Set(paths))
  }

  @Test
  static func multiArtifactFailuresReportDeterministicallyByInputOrder() {
    let paths = ["/tmp/first.dmg", "/tmp/second.dmg", "/tmp/third.dmg"]

    #expect(throws: Notarize.ArtifactFailure.submissionFailed("/tmp/first.dmg")) {
      try Notarize.notarizeArtifacts(paths: paths) { path in
        if path == "/tmp/first.dmg" {
          Thread.sleep(forTimeInterval: 0.08)
          throw Notarize.ArtifactFailure.submissionFailed(path)
        }
        if path == "/tmp/second.dmg" {
          throw Notarize.ArtifactFailure.stapleFailed(path)
        }
      }
    }
  }
}
