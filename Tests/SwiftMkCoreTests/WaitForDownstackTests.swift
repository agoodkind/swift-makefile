//
//  WaitForDownstackTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-25.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - WaitForDownstackTests

enum WaitForDownstackTests {
  struct Scenario: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// Newest run at each check, as "status" or "status conclusion". Empty means no run.
    let runs: [String]
    let succeeds: Bool
  }

  static let scenarios = [
    Scenario(
      testDescription: "waits for a running check, then passes",
      runs: ["queued", "in_progress", "completed success"],
      succeeds: true),
    Scenario(
      testDescription: "fails after a repeated failure",
      runs: ["completed failure", "completed failure"],
      succeeds: false),
    Scenario(
      testDescription: "keeps waiting when a canceled run restarts",
      runs: ["completed cancelled", "queued", "completed success"],
      succeeds: true),
    Scenario(
      testDescription: "passes when the base branch has no run",
      runs: ["", ""],
      succeeds: true),
  ]

  /// The first branch only shares a name prefix with the base branch.
  private static let references = """
    [{"ref":"refs/heads/below-2","object":{"sha":"x"}},
    {"ref":"refs/heads/below","object":{"sha":"s"}}]
    """

  @Test(arguments: scenarios)
  static func followsDownstackRun(_ scenario: Scenario) {
    let target = DownstackWait.Target(
      repository: "owner/repo",
      workflowPath: DownstackWait.workflowPath(
        reference: "owner/repo/.github/workflows/ci.yml@refs/pull/2/merge",
        repository: "owner/repo"),
      branch: "below")
    var remaining = scenario.runs
    var pauses = 0
    let succeeded = DownstackWait.wait(
      for: target,
      fetch: { path in
        if path.contains("matching-refs") { return Data(references.utf8) }
        #expect(path.contains("head_sha=s&"))
        return runList(newest: remaining.removeFirst())
      },
      pause: { pauses += 1 })
    #expect(succeeded == scenario.succeeds)
    #expect(remaining.isEmpty)
    #expect(pauses == scenario.runs.count - 1)
  }

  @Test
  static func startsWhenBaseBranchIsDeleted() {
    let target = DownstackWait.Target(
      repository: "owner/repo",
      workflowPath: "ci.yml",
      branch: "gone")
    let succeeded = DownstackWait.wait(
      for: target,
      fetch: { _ in Data("[]".utf8) },
      pause: { Issue.record("waited for a deleted branch") })
    #expect(succeeded)
  }

  /// An older canceled run and a failure in another workflow must not affect the result.
  private static func runList(newest: String) -> Data {
    var runs = [
      #"{"id":3,"path":"other.yml","status":"completed","conclusion":"failure","html_url":"u"}"#
    ]
    let fields = newest.split(separator: " ")
    if let status = fields.first {
      let conclusion = fields.count > 1 ? "\"\(fields[1])\"" : "null"
      let path = ".github/workflows/ci.yml"
      runs.append(
        """
        {"id":1,"path":"\(path)","status":"completed","conclusion":"cancelled","html_url":"u"}
        """)
      runs.append(
        """
        {"id":2,"path":"\(path)","status":"\(status)","conclusion":\(conclusion),"html_url":"u"}
        """)
    }
    return Data("{\"workflow_runs\":[\(runs.joined(separator: ","))]}".utf8)
  }
}
