//
//  CIWatchQueue.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CIWatchQueue

package struct CIWatchQueue {
  private struct Page: Decodable {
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

  private static let appearanceGrace: TimeInterval = 60
  private static let pollInterval: TimeInterval = 15
  private let workflow: CIWorkflowSupport

  package init() { workflow = CIWorkflowSupport() }
  init(workflow: CIWorkflowSupport) { self.workflow = workflow }

  package func run(poolLabel: String, timeoutSeconds: Int) throws {
    guard !poolLabel.isEmpty, timeoutSeconds >= 0 else {
      throw CIWorkflowSupport.Failure("Supply a pool label and a nonnegative timeout.")
    }
    let repo = try workflow.require("GITHUB_REPOSITORY")
    let runID = try workflow.require("GITHUB_RUN_ID")
    Output.debug("ci: watching queued jobs for run \(runID)")
    _ = try workflow.require("GH_TOKEN")
    let endpoint = "repos/\(repo)/actions/runs/\(runID)"
    let start = workflow.now()
    let timeout = TimeInterval(timeoutSeconds)
    var sawJob = false
    while true {
      let jobs: [Job]
      do {
        jobs = try poolJobs(endpoint: endpoint, label: poolLabel)
      } catch {
        if workflow.now().timeIntervalSince(start) >= timeout {
          workflow.log("GitHub did not report jobs before the timeout.")
          return
        }
        workflow.sleep(Self.pollInterval)
        continue
      }
      let now = workflow.now()
      let queued = jobs.filter { $0.status == "queued" }
      if queued.isEmpty {
        if sawJob || !jobs.isEmpty || now.timeIntervalSince(start) >= Self.appearanceGrace {
          return
        }
        workflow.sleep(Self.pollInterval)
        continue
      }
      sawJob = true
      let formatter = ISO8601DateFormatter()
      let dates = queued.compactMap(\.createdAt).compactMap(formatter.date)
      guard let oldest = dates.min() else {
        throw CIWorkflowSupport.Failure("GitHub omitted the queue creation time for \(poolLabel).")
      }
      let remaining = timeout - now.timeIntervalSince(oldest)
      if remaining <= 0 {
        workflow.log("The job on \(poolLabel) exceeded the queue timeout. Cancelling run \(runID).")
        try workflow.run("gh", ["api", "-X", "POST", "\(endpoint)/cancel"])
        return
      }
      workflow.sleep(min(Self.pollInterval, remaining))
    }
  }

  private func poolJobs(endpoint: String, label: String) throws -> [Job] {
    Output.debug("ci: listing jobs with runner label \(label)")
    let body = try workflow.run(
      "gh", ["api", "--paginate", "--slurp", "\(endpoint)/jobs?per_page=100"])
    return try workflow.decode([Page].self, from: body).flatMap(\.jobs).filter { job in
      job.labels.contains { $0.caseInsensitiveCompare(label) == .orderedSame }
    }
  }
}
