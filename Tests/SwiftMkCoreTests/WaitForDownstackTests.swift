//
//  WaitForDownstackTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-25.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

// MARK: - WaitForDownstackTests

enum WaitForDownstackTests {
  struct Scenario: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// State of the downstack run at each check. The last state repeats.
    let states: [String]
    let exitCode: Int32
    let checks: Int
  }

  static let scenarios = [
    Scenario(
      testDescription: "waits for a running check, then passes",
      states: ["queued null", "in_progress null", "completed \"success\""],
      exitCode: 0,
      checks: 3),
    Scenario(
      testDescription: "fails after a repeated failure",
      states: ["completed \"failure\""],
      exitCode: 1,
      checks: 2),
    Scenario(
      testDescription: "keeps waiting when a canceled run restarts",
      states: ["completed \"cancelled\"", "queued null", "completed \"success\""],
      exitCode: 0,
      checks: 3),
    Scenario(
      testDescription: "passes when the base branch has no run",
      states: ["missing"],
      exitCode: 0,
      checks: 2),
  ]

  @Test(arguments: scenarios)
  static func followsDownstackRun(_ scenario: Scenario) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("downstack-\(UUID().uuidString)")
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      let removal = Result { try files.removeItem(at: root) }
      if case .failure(let error) = removal {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    let states = scenario.states.joined(separator: "\n") + "\n"
    try states.write(
      to: root.appendingPathComponent("states"),
      atomically: true,
      encoding: .utf8)
    let gh = root.appendingPathComponent("gh")
    try fakeGH.write(to: gh, atomically: true, encoding: .utf8)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)

    let repository = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
      "bash", repository.appendingPathComponent(".github/actions/wait-for-downstack/wait.sh").path,
    ]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = root.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
    environment["FAKE_ROOT"] = root.path
    environment["GH_TOKEN"] = "unused"
    environment["BASE_BRANCH"] = "below"
    environment["GITHUB_REPOSITORY"] = "owner/repo"
    environment["GITHUB_WORKFLOW_REF"] = "owner/repo/.github/workflows/ci.yml@refs/pull/2/merge"
    environment["POLL_INTERVAL_SECONDS"] = "0"
    process.environment = environment
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()

    let checks = try String(contentsOf: root.appendingPathComponent("checks"), encoding: .utf8)
    #expect(process.terminationStatus == scenario.exitCode)
    #expect(checks.count == scenario.checks)
  }

  /// Stands in for `gh api`: returns the branch, then the next run state for each check.
  private static let fakeGH = #"""
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ "$2" == *matching-refs* ]]; then
      echo '[{"ref":"refs/heads/below-2","object":{"sha":"x"}},{"ref":"refs/heads/below","object":{"sha":"s"}}]'
      exit 0
    fi
    [[ "$2" == *head_sha=s* ]]
    printf '.' >> "$FAKE_ROOT/checks"
    line="$(wc -c < "$FAKE_ROOT/checks" | tr -d ' ')"
    last="$(wc -l < "$FAKE_ROOT/states" | tr -d ' ')"
    state="$(sed -n "$((line < last ? line : last))p" "$FAKE_ROOT/states")"
    other='{"id":9,"path":".github/workflows/other.yml","status":"completed","conclusion":"failure","html_url":"u"}'
    if [[ "$state" == missing ]]; then
      echo "{\"workflow_runs\":[$other]}"
      exit 0
    fi
    read -r status conclusion <<< "$state"
    old='{"id":1,"path":".github/workflows/ci.yml","status":"completed","conclusion":"cancelled","html_url":"u"}'
    new="{\"id\":2,\"path\":\".github/workflows/ci.yml\",\"html_url\":\"u\","
    new+="\"status\":\"$status\",\"conclusion\":$conclusion}"
    echo "{\"workflow_runs\":[$old,$new,$other]}"
    """#
}
