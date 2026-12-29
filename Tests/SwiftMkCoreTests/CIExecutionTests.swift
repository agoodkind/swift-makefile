//
//  CIExecutionTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - CIExecutionTests

enum CIExecutionTests {
  private final class Runner {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString)
    var calls: [CIWorkflowSupport.Command] = []
    var delays: [TimeInterval] = []
    var log = ""
    var failure = ""
    var onNotarize: (() throws -> Void)?
    var errorOutput = "fixture-key failed"

    var state: URL { directory.appendingPathComponent("stages") }
    var manifest: URL { directory.appendingPathComponent("checksums.txt") }

    var statuses: [String] {
      calls.filter { $0.executable == "gh" }.map { command in
        command.arguments.filter { $0.contains("=") }.joined(separator: " ")
      }
    }

    func workflow(_ overrides: [String: String] = [:]) -> CIWorkflowSupport {
      var env = [
        "GITHUB_REPOSITORY": "owner/example", "GITHUB_SHA": "merge", "PR_HEAD_SHA": "head",
        "SWIFT_MK_BIN": "engine", "SWIFT_MK_DIST_DIR": directory.path,
        "RELEASE_DRY_RUN": "true", "STAGE_STATE_FILE": state.path,
        "APPLE_NOTARY_KEY_BASE64": "fixture-key", "APPLE_NOTARY_KEY_ID": "fixture-id",
        "APPLE_NOTARY_ISSUER_ID": "fixture-issuer", "GH_TOKEN": "fixture-token",
      ]
      env.merge(overrides) { _, new in new }
      return CIWorkflowSupport(
        environment: env,
        execute: { command in
          self.calls.append(command)
          if command.arguments.first == "notarize" { try self.onNotarize?() }
          if command.executable == "shasum" {
            let checksum = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            return Shell.Result(status: 0, stdout: checksum + "  file\n", stderr: "")
          }
          if command.arguments.first == self.failure {
            return Shell.Result(status: 1, stdout: "", stderr: self.errorOutput)
          }
          return Shell.Result(status: 0, stdout: "", stderr: "")
        },
        log: { self.log += $0 },
        sleep: { self.delays.append($0) })
    }
  }

  private static func fixture() throws -> Runner {
    let runner = Runner()
    try FileManager.default.createDirectory(at: runner.directory, withIntermediateDirectories: true)
    return runner
  }

  @Test
  static func provisionsBeforeVerificationWithScopedCredentials() throws {
    let runner = try fixture()
    defer { removeTemporary(runner.directory.path) }
    let workflow = runner.workflow([
      "SETUP_TARGET": "ci-provision", "MAKE_ARGS": "-C project CODE_SIGN_STYLE=Manual",
      "TEAM_ID": "team", "CODE_SIGN_KEYCHAIN": "/Keychains/Test Runner", "CERT_SHA1": "cert",
    ])
    try CIVerify(workflow: workflow).run()
    let make = runner.calls.filter { $0.executable == "make" }
    #expect(
      make.compactMap(\.arguments.first) == [
        "ci-provision", "verify-quality", "verify-build", "verify-test",
      ])
    let setup = try #require(make.first)
    #expect(setup.arguments.contains("CODE_SIGN_KEYCHAIN=/Keychains/Test Runner"))
    #expect(setup.arguments.contains("CODE_SIGN_STYLE=Manual"))
    for key in ["APPLE_NOTARY_KEY_BASE64", "APPLE_NOTARY_KEY_ID", "APPLE_NOTARY_ISSUER_ID"] {
      #expect(setup.environment[key] == workflow.environment[key])
      #expect(runner.calls.dropFirst().allSatisfy { $0.environment[key] == nil })
    }
    #expect(try String(contentsOf: runner.state, encoding: .utf8) == "Quality\nBuild\nTests\n")
    #expect(
      runner.calls.filter { $0.executable == "gh" }.allSatisfy { command in
        command.arguments.contains("repos/owner/example/statuses/head")
      })
    #expect(runner.statuses.count == 3)
  }

  @Test
  static func simpleVerificationRunsMakeVerify() throws {
    let runner = Runner()
    try CIVerify(workflow: runner.workflow(["RELEASE_DRY_RUN": "false"])).run()
    #expect(runner.calls.map(\.arguments) == [["verify"]])
  }

  @Test
  static func failedQualityStopsBuildAndFinalizesPendingStages() throws {
    let runner = try fixture()
    defer { removeTemporary(runner.directory.path) }
    runner.failure = "verify-quality"
    let workflow = runner.workflow(["TARGETS_OUTCOME": "failure"])
    #expect(throws: CIWorkflowSupport.Failure.self) { try CIVerify(workflow: workflow).run() }
    #expect(!runner.calls.contains { $0.arguments.contains("verify-build") })
    #expect(!runner.calls.contains { $0.arguments.contains("verify-test") })
    #expect(try String(contentsOf: runner.state, encoding: .utf8) == "")
    try CIVerify(workflow: workflow).finalize()
    #expect(
      runner.statuses == [
        "context=Quality state=failure description=failure",
        "context=Build state=error description=cancelled",
        "context=Tests state=error description=cancelled",
        "context=Release state=error description=cancelled",
      ])
  }

  @Test(arguments: ["success", "failure", "cancelled", "skipped"])
  static func finalizesRelease(outcome: String) throws {
    let runner = try fixture()
    defer { removeTemporary(runner.directory.path) }
    let workflow = runner.workflow([
      "SIGN_RELEASE": String(outcome != "skipped"), "RELEASE_OUTCOME": outcome,
    ])
    try CIVerify(workflow: workflow).run()
    try CIVerify(workflow: workflow).finalize()
    #expect(runner.statuses.last?.hasSuffix("description=\(outcome)") == true)
  }

  @Test
  static func attemptsEverySkippedStatusEvenAfterReportingError() throws {
    let runner = Runner()
    runner.failure = "api"
    try CIVerify(workflow: runner.workflow()).publishSkipped()
    let names = ["Quality", "Build", "Tests", "Release"]
    #expect(runner.statuses == names.map { "context=\($0) state=success description=skipped" })
    #expect(!runner.log.contains("fixture-key"))
  }

  @Test
  static func checksumsIncludeStapledFilesAndExcludeTheManifest() throws {
    let runner = try fixture()
    defer { removeTemporary(runner.directory.path) }
    for name in ["App Build.dmg", "tool.zip", "source.tar.gz"] {
      try Data().write(to: runner.directory.appendingPathComponent(name))
    }
    let disk = runner.directory.appendingPathComponent("App Build.dmg")
    runner.onNotarize = { try Data("abc".utf8).write(to: disk) }
    let workflow = runner.workflow([
      "NOTARIZE": "true", "NOTARIZE_PATTERN": "*.dmg *.zip", "CERT_SHA1": "cert",
    ])
    let release = CIRelease(workflow: workflow)
    try release.build()
    #expect(runner.calls.first?.arguments.contains("DMG_SIGN_IDENTITY=cert") == true)
    let notarize = try #require(runner.calls.first { $0.arguments.first == "notarize" })
    let zip = runner.directory.appendingPathComponent("tool.zip")
    #expect(notarize.arguments.first == "notarize")
    let selected = notarize.arguments.dropFirst().map {
      URL(fileURLWithPath: $0).standardizedFileURL
    }
    #expect(selected == [disk.standardizedFileURL, zip.standardizedFileURL])
    #expect(notarize.environment["APPLE_NOTARY_KEY_BASE64"] != nil)
    let manifest = try String(contentsOf: runner.manifest, encoding: .utf8)
    #expect(
      manifest.hasPrefix(
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  App Build.dmg\n"))
    #expect(manifest.contains("  source.tar.gz\n"))
    #expect(manifest.contains("  tool.zip\n"))
    #expect(!manifest.contains("checksums.txt"))
    try FileManager.default.removeItem(at: zip)
    #expect(throws: CIWorkflowSupport.Failure.self) { try release.build() }
  }

  @Test
  static func rejectsChangedArtifactsDuringChecksumVerification() throws {
    let runner = try fixture()
    defer { removeTemporary(runner.directory.path) }
    try Data().write(to: runner.directory.appendingPathComponent("app.zip"))
    var changed = false
    let release = CIRelease(workflow: runner.workflow()) { _ in
      defer { changed = true }
      return String(repeating: changed ? "1" : "0", count: 64)
    }
    #expect(throws: CIWorkflowSupport.Failure.self) { try release.build() }
  }

  @Test(arguments: ["matching", "mismatched", "missing"])
  static func verifiesPublishedAsset(result: String) throws {
    let runner = Runner()
    let workflow = runner.workflow([
      "RELEASE_REPO": "owner/example", "RELEASE_TAG": "26.12.28",
      "RELEASE_ASSET_TEMPLATE": "app-__ARTIFACT_VERSION__.dmg", "ARTIFACT_VERSION": "26.12.28",
      "RELEASE_TEAM_ID": "team", "RELEASE_BINARY": "app",
    ])
    let release = CIRelease(workflow: workflow)
    if result == "matching" {
      try release.verify()
      #expect(runner.delays.isEmpty)
    } else {
      runner.failure = "verify-release"
      runner.errorOutput = result == "missing" ? "Missing asset" : "Unexpected release version"
      #expect(throws: CIWorkflowSupport.Failure.self) { try release.verify() }
      #expect(runner.log.contains(runner.errorOutput))
      #expect(runner.delays == [15, 15, 15, 15])
    }
    let first = try #require(runner.calls.first)
    #expect(first.environment["GH_TOKEN"] != nil)
    #expect(
      first.arguments == [
        "verify-release", "--repo", "owner/example", "--tag", "26.12.28", "--asset",
        "app-26.12.28.dmg", "--binary", "app", "--team-id", "team", "--require-signature",
      ])
  }

  @Test
  static func releaseBuildStreamsLiveEvenWithNotaryCredentialsInEnvironment() throws {
    let runner = try fixture()
    defer { removeTemporary(runner.directory.path) }
    try Data("abc".utf8).write(to: runner.directory.appendingPathComponent("app.dmg"))
    let workflow = runner.workflow([
      "NOTARIZE": "true", "NOTARIZE_PATTERN": "*.dmg",
    ])
    try CIRelease(workflow: workflow).build()
    let makeCall = try #require(runner.calls.first { $0.executable == "make" })
    let notarizeCall = try #require(runner.calls.first { $0.arguments.first == "notarize" })
    #expect(makeCall.stream)
    #expect(makeCall.sensitiveValues.contains("fixture-key"))
    #expect(notarizeCall.stream)
    #expect(runner.log.contains("ci: running make release-build"))
  }

  @Test
  static func redactingLineForwarderStreamsCompleteLinesAndRedactsAcrossChunks() {
    let forwarder = CIWorkflowSupport.RedactingLineForwarder(
      sensitiveValues: ["super-secret-token"])
    let first = forwarder.append(Data("building with super-".utf8))
    #expect(first.isEmpty)
    let second = forwarder.append(Data("secret-token done\ntrailing".utf8))
    #expect(String(decoding: second, as: UTF8.self) == "building with [redacted] done\n")
    let remainder = forwarder.flush()
    #expect(String(decoding: remainder, as: UTF8.self) == "trailing")
  }
}
