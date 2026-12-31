//
//  CIControlPlaneTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - CIControlPlaneTests

enum CIControlPlaneTests {
  private final class Runner {
    var date = Date(timeIntervalSince1970: 1_798_416_000)
    var output = ""
    var logs = ""
    var calls: [CIWorkflowSupport.Command] = []
    var replies: [Shell.Result] = []
    var delays: [TimeInterval] = []
    var locks: [String] = []

    func workflow(_ inputs: [String: String] = [:]) -> CIWorkflowSupport {
      var env = [
        "GITHUB_OUTPUT": "output", "GITHUB_REPOSITORY": "org/project", "GITHUB_RUN_ID": "123",
        "GITHUB_SHA": "head", "GITHUB_REF": "refs/heads/main", "GITHUB_REF_NAME": "main",
        "REPO_DEFAULT_BRANCH": "main", "GITHUB_EVENT_NAME": "push", "GH_TOKEN": "fixture-token",
        "HOSTED_LABEL": "hosted", "POOL_LABEL": "pool", "CAPACITY_URL": "https://example.org",
      ]
      env.merge(inputs) { _, new in new }
      return CIWorkflowSupport(
        environment: env,
        execute: { command in
          self.calls.append(command)
          guard !self.replies.isEmpty else {
            Issue.record("Unexpected call to \(command.executable).")
            throw CIWorkflowSupport.Failure("Unexpected command.")
          }
          return self.replies.removeFirst()
        },
        append: { path, text in
          #expect(path == "output")
          self.output += text
        },
        log: { self.logs += $0 },
        now: { self.date },
        sleep: { delay in
          self.delays.append(delay)
          self.date.addTimeInterval(delay)
        })
    }

    func reply(_ body: String = "", status: Int32 = 0, error: String = "") {
      replies.append(Shell.Result(status: status, stdout: body, stderr: error))
    }

    func brew(refreshed: Bool = false) -> CIBrew {
      let files = CIBrew.Files(
        refreshed: { _ in refreshed },
        acquire: { path in
          self.locks.append(path)
          return true
        },
        release: { path in self.locks.removeAll { $0 == path } })
      return CIBrew(workflow: workflow(), files: files)
    }
  }

  @Test(arguments: [true, false])
  static func pushUsesPreviousCommit(skip: Bool) throws {
    let runner = Runner()
    let workflow = runner.workflow(["SKIP_UNCHANGED": String(skip), "SWIFT_MK_DIFF_BASE": "before"])
    try CIDetectChanges(workflow: workflow) { context in
      #expect(context["SWIFT_MK_DIFF_BASE"] == "before")
      #expect(context["SWIFT_MK_DIFF_HEAD"] == "head")
      return false
    }.run()
    #expect(runner.output == "changed=false\nrun=\(!skip)\n")
    #expect(runner.calls.isEmpty)
  }

  @Test
  static func pullRequestUsesMergeBaseAndBranchHead() throws {
    let runner = Runner()
    let workflow = runner.workflow([
      "GITHUB_EVENT_NAME": "pull_request", "GITHUB_HEAD_REF": "topic",
      "PR_HEAD_SHA": "branch", "PR_BASE_SHA": "base", "SWIFT_MK_DIFF_BASE": "push",
    ])
    runner.reply("ancestor\n")
    try CIDetectChanges(workflow: workflow) { context in
      #expect(context["SWIFT_MK_DIFF_HEAD"] == "branch")
      #expect(context["SWIFT_MK_DIFF_BASE"] == "ancestor")
      return true
    }.run()
    #expect(runner.calls.first?.arguments == ["merge-base", "base", "branch"])
    #expect(runner.output == "changed=true\nrun=true\n")
  }

  @Test
  static func skipAvoidsCapacityCheckAndImport() throws {
    let runner = Runner()
    let workflow = runner.workflow(["RUN": "false", "IMPORT_SIGNING_CERT": "true"])
    try CIRunnerPlan(workflow: workflow).run()
    #expect(runner.calls.isEmpty)
    #expect(
      runner.output == "run=false\nlabel=ubuntu-latest\ndisplay=Skipped\non_pool=false\n"
        + "timeout_minutes=60\nsign_release=false\nimport_signing_cert=false\n")
  }

  @Test(arguments: [true, false])
  static func selectsAvailableRunnerForDryRun(pool: Bool) throws {
    let runner = Runner()
    runner.reply(#"{"available":\#(pool),"hosted_free":true}"#)
    let workflow = runner.workflow([
      "RELEASE_DRY_RUN": "true", "RELEASE_TIMEOUT_MINUTES": "99", "IMPORT_SIGNING_CERT": "true",
    ])
    try CIRunnerPlan(workflow: workflow).run()
    let label = pool ? "pool" : "hosted"
    let display = pool ? "Self-hosted" : "GitHub-hosted"
    #expect(
      runner.output == "run=true\nlabel=\(label)\ndisplay=\(display)\non_pool=\(pool)\n"
        + "timeout_minutes=99\nsign_release=true\nimport_signing_cert=true\n")
  }

  @Test
  static func forkCannotForcePoolOrSignedDryRun() throws {
    let runner = Runner()
    let workflow = runner.workflow([
      "IS_FORK_PR": "true", "FORCE_POOL": "true", "RELEASE_DRY_RUN": "true",
      "IMPORT_SIGNING_CERT": "true",
    ])
    try CIRunnerPlan(workflow: workflow).run()
    #expect(runner.calls.isEmpty)
    #expect(runner.output.contains("label=hosted\n"))
    #expect(
      runner.output.hasSuffix("timeout_minutes=60\nsign_release=false\nimport_signing_cert=false\n")
    )
  }

  @Test
  static func logsCapacityFailureWithoutBearerAndUsesHostedRunner() throws {
    let runner = Runner()
    runner.reply("response", status: 7, error: "unreachable private-value")
    let workflow = runner.workflow(["CAPACITY_TOKEN": "private-value"])
    try CIRunnerPlan(workflow: workflow).run()
    #expect(runner.logs.contains("curl exited 7"))
    #expect(runner.logs.contains("responseunreachable"))
    #expect(!runner.logs.contains("private-value"))
    #expect(runner.output.contains("label=hosted\n"))
  }

  @Test(arguments: [true, false])
  static func cancelsOnlyIfPoolJobRemainsQueued(starts: Bool) throws {
    let runner = Runner()
    let queued = #"{"labels":["POOL"],"status":"queued","created_at":"2026-12-28T00:00:00Z"}"#
    let started = #"{"labels":["POOL"],"status":"in_progress"}"#
    runner.reply(#"[{"jobs":[]},{"jobs":[\#(queued)]}]"#)
    runner.reply(#"[{"jobs":[\#(starts ? started : queued)]}]"#)
    if !starts { runner.reply() }
    try CIWatchQueue(workflow: runner.workflow()).run(poolLabel: "pool", timeoutSeconds: 15)
    #expect(runner.delays == [15])
    let posts = runner.calls.filter { $0.arguments.contains("POST") }
    if starts {
      #expect(posts.isEmpty)
    } else {
      #expect(
        posts.map(\.arguments) == [
          ["api", "-X", "POST", "repos/org/project/actions/runs/123/cancel"]
        ])
    }
  }

  @Test
  static func reportsQueueAgeAtEachPollUntilTheJobStarts() throws {
    let runner = Runner()
    let queued = #"{"labels":["POOL"],"status":"queued","created_at":"2026-12-28T00:00:00Z"}"#
    runner.reply(#"[{"jobs":[]}]"#)
    runner.reply(#"[{"jobs":[\#(queued)]}]"#)
    runner.reply(#"[{"jobs":[\#(queued)]}]"#)
    runner.reply(#"[{"jobs":[{"labels":["pool"],"status":"in_progress"}]}]"#)
    try CIWatchQueue(workflow: runner.workflow()).run(poolLabel: "pool", timeoutSeconds: 60)
    #expect(runner.logs.contains("GitHub has not listed a job for pool after 0s."))
    #expect(runner.logs.contains("The oldest job has waited 15s. It times out in 45s."))
    #expect(runner.logs.contains("The oldest job has waited 30s. It times out in 30s."))
    #expect(runner.logs.hasSuffix("GitHub reports in_progress for pool."))
    #expect(runner.delays == [15, 15, 15])
  }

  @Test(arguments: ["already locked", "Another active Homebrew process"])
  static func retriesOnlyBusyHomebrewLocks(message: String) throws {
    let runner = Runner()
    runner.reply(status: 1, error: message)
    runner.reply()
    try runner.brew().run(update: false, packages: ["swiftlint"])
    #expect(runner.delays == [10])
    #expect(runner.calls.count == 2)
    for call in runner.calls {
      #expect(call.environment["HOMEBREW_NO_AUTO_UPDATE"] == "1")
      #expect(call.arguments == ["install", "swiftlint"])
      #expect(call.stream)
    }
    #expect(runner.locks.isEmpty)
  }

  @Test
  static func failsImmediatelyOnOtherBrewErrors() {
    let runner = Runner()
    runner.reply(status: 1, error: "Unknown formula")
    #expect(throws: CIWorkflowSupport.Failure.self) {
      try runner.brew().run(update: false, packages: ["unknown"])
    }
    #expect(runner.calls.count == 1)
    #expect(runner.delays.isEmpty)
    #expect(runner.locks.isEmpty)
  }

  @Test(arguments: [true, false])
  static func bootRefreshSkipsOnlyUpdate(refreshed: Bool) throws {
    let runner = Runner()
    runner.reply()
    runner.reply()
    try runner.brew(refreshed: refreshed).run(update: true, packages: ["swiftlint"])
    let expected =
      refreshed ? [["install", "swiftlint"]] : [["update"], ["install", "swiftlint"]]
    #expect(runner.calls.map(\.arguments) == expected)
  }

  @Test(arguments: ["manual", "prerelease", "stable"])
  static func releaseOnMerge(track: String) throws {
    let runner = Runner()
    let workflow = runner.workflow(["RELEASE_ON_MERGE": track])
    if track == "stable" {
      runner.reply(#"[[{"ref":"refs/tags/26.12.28"}]]"#)
      runner.reply(status: 1, error: "release not found")
    }
    try CIReleaseSource(workflow: workflow).run()
    let selected = track == "manual" ? "" : track
    let tag = track == "stable" ? "26.12.28-r1" : ""
    #expect(
      runner.output == "enabled=\(!selected.isEmpty)\nrelease_track=\(selected)\n"
        + "source_sha=head\nrelease_tag=\(tag)\n")
  }

  @Test
  static func dispatchSelectsFirstAvailableStableTag() throws {
    let runner = Runner()
    runner.reply(#"[[{"ref":"refs/tags/26.12.28-r1"}]]"#)
    runner.reply(status: 1, error: "release not found")
    let workflow = runner.workflow(["GITHUB_EVENT_NAME": "workflow_dispatch"])
    try CIReleaseSource(workflow: workflow).run()
    #expect(
      runner.output == "enabled=true\nrelease_track=stable\nsource_sha=head\nrelease_tag=26.12.28\n"
    )
  }

  @Test
  static func cancelsOnlyRunsWithPoolJobPastThresholdAndDeduplicatesRunIDs() throws {
    let runner = Runner()
    let formatter = ISO8601DateFormatter()
    let stranded = formatter.string(from: runner.date.addingTimeInterval(-180))
    let fresh = formatter.string(from: runner.date.addingTimeInterval(-30))
    runner.reply(#"[{"workflow_runs":[{"id":101},{"id":102}]}]"#)
    runner.reply(#"[{"workflow_runs":[{"id":102},{"id":103}]}]"#)
    runner.reply(
      #"[{"jobs":[{"labels":["pool"],"status":"queued","created_at":"\#(stranded)"}]}]"#)
    runner.reply()
    runner.reply(
      #"[{"jobs":[{"labels":["pool"],"status":"queued","created_at":"\#(fresh)"}]}]"#)
    runner.reply(
      #"[{"jobs":[{"labels":["hosted"],"status":"queued","created_at":"\#(stranded)"}]}]"#)

    try CICancelStrandedPoolJobs(workflow: runner.workflow()).run(
      poolLabel: "pool", stuckThresholdSeconds: 120)

    #expect(
      runner.calls.map(\.arguments) == [
        [
          "api", "--paginate", "--slurp",
          "repos/org/project/actions/runs?status=in_progress&per_page=100",
        ],
        [
          "api", "--paginate", "--slurp",
          "repos/org/project/actions/runs?status=queued&per_page=100",
        ],
        ["api", "--paginate", "--slurp", "repos/org/project/actions/runs/101/jobs?per_page=100"],
        ["api", "-X", "POST", "repos/org/project/actions/runs/101/cancel"],
        ["api", "--paginate", "--slurp", "repos/org/project/actions/runs/102/jobs?per_page=100"],
        ["api", "--paginate", "--slurp", "repos/org/project/actions/runs/103/jobs?per_page=100"],
      ])
  }

  @Test
  static func continuesScanningAfterCancelFailure() throws {
    let runner = Runner()
    let stranded = ISO8601DateFormatter().string(from: runner.date.addingTimeInterval(-200))
    runner.reply(#"[{"workflow_runs":[{"id":201},{"id":202}]}]"#)
    runner.reply(#"[{"workflow_runs":[]}]"#)
    runner.reply(
      #"[{"jobs":[{"labels":["pool"],"status":"queued","created_at":"\#(stranded)"}]}]"#)
    runner.reply(status: 1, error: "conflict")
    runner.reply(
      #"[{"jobs":[{"labels":["pool"],"status":"queued","created_at":"\#(stranded)"}]}]"#)
    runner.reply()

    try CICancelStrandedPoolJobs(workflow: runner.workflow()).run(
      poolLabel: "pool", stuckThresholdSeconds: 120)

    #expect(runner.logs.contains("Cancellation of run 201 failed."))
    #expect(
      runner.calls.last?.arguments == [
        "api", "-X", "POST", "repos/org/project/actions/runs/202/cancel",
      ])
  }
}
