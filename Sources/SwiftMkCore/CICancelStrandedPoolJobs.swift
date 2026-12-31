//
//  CICancelStrandedPoolJobs.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CICancelStrandedPoolJobs

package struct CICancelStrandedPoolJobs {
  private struct RunsPage: Decodable {
    let workflowRuns: [WorkflowRun]

    enum CodingKeys: String, CodingKey {
      case workflowRuns = "workflow_runs"
    }
  }

  private struct WorkflowRun: Decodable {
    let id: Int
  }

  private struct JobsPage: Decodable {
    let jobs: [Job]
  }

  private struct Job: Decodable {
    let labels: [String]
    let status: String
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
      case labels
      case status
      case createdAt = "created_at"
    }
  }

  private let workflow: CIWorkflowSupport

  package init() { self.init(workflow: CIWorkflowSupport()) }
  init(workflow: CIWorkflowSupport) { self.workflow = workflow }

  package func run(poolLabel: String, stuckThresholdSeconds: Int) throws {
    guard !poolLabel.isEmpty, stuckThresholdSeconds >= 0 else {
      throw CIWorkflowSupport.Failure("Supply a pool label and a nonnegative stuck threshold.")
    }
    let repo = try workflow.require("GITHUB_REPOSITORY")
    _ = try workflow.require("GH_TOKEN")
    let runsEndpoint = "repos/\(repo)/actions/runs"
    let scanDate = workflow.now()
    let threshold = TimeInterval(stuckThresholdSeconds)

    let active = try listRunIDs(endpoint: runsEndpoint, status: "in_progress")
    let waiting = try listRunIDs(endpoint: runsEndpoint, status: "queued")
    let runIDs = Set(active).union(waiting).sorted()
    Output.debug("ci: checking \(runIDs.count) runs for stranded \(poolLabel) jobs")

    for runID in runIDs {
      try checkRun(
        runID,
        runsEndpoint: runsEndpoint,
        poolLabel: poolLabel,
        scanDate: scanDate,
        threshold: threshold)
    }
  }

  private func listRunIDs(endpoint: String, status: String) throws -> [Int] {
    Output.debug("ci: listing \(status) workflow runs")
    let body = try workflow.run(
      "gh", ["api", "--paginate", "--slurp", "\(endpoint)?status=\(status)&per_page=100"])
    return try workflow.decode([RunsPage].self, from: body).flatMap(\.workflowRuns).map(\.id)
  }

  private func checkRun(
    _ runID: Int,
    runsEndpoint: String,
    poolLabel: String,
    scanDate: Date,
    threshold: TimeInterval
  ) throws {
    Output.debug("ci: inspecting queued \(poolLabel) jobs for run \(runID)")
    let body = try workflow.run(
      "gh", ["api", "--paginate", "--slurp", "\(runsEndpoint)/\(runID)/jobs?per_page=100"])
    let jobs = try workflow.decode([JobsPage].self, from: body).flatMap(\.jobs)
    let queued = jobs.filter { job in
      job.status == "queued"
        && job.labels.contains { $0.caseInsensitiveCompare(poolLabel) == .orderedSame }
    }
    let formatter = ISO8601DateFormatter()
    for job in queued {
      guard let createdRaw = job.createdAt, let created = formatter.date(from: createdRaw) else {
        workflow.log("Run \(runID) has a queued \(poolLabel) job with an invalid creation time.")
        continue
      }
      let age = scanDate.timeIntervalSince(created)
      if age < threshold { continue }
      workflow.log(
        "A pool job in run \(runID) has waited \(Int(age)) seconds. Requesting cancellation.")
      do {
        try workflow.run("gh", ["api", "-X", "POST", "\(runsEndpoint)/\(runID)/cancel"])
      } catch {
        Output.warning("ci: cancellation of run \(runID) failed: \(error)")
        workflow.log("Cancellation of run \(runID) failed. Checking the remaining runs.")
      }
      return
    }
  }
}
