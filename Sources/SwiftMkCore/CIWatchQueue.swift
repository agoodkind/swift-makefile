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

  package init() { self.init(workflow: CIWorkflowSupport()) }
  init(workflow: CIWorkflowSupport) { self.workflow = workflow }

  package func run(poolLabel: String, timeoutSeconds: Int) throws {
    guard !poolLabel.isEmpty, timeoutSeconds >= 0 else {
      throw CIWorkflowSupport.Failure("Supply a pool label and a nonnegative timeout.")
    }
    let repo = try workflow.require("GITHUB_REPOSITORY")
    let runID = try workflow.require("GITHUB_RUN_ID")
    Output.debug("ci: watching queued jobs for run \(runID)")
    _ = try workflow.require("GH_TOKEN")
    workflow.log("Watching \(poolLabel) for run \(runID). The queue timeout is \(timeoutSeconds)s.")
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
        workflow.log(
          "GitHub did not return the \(poolLabel) queue. Retrying in \(Int(Self.pollInterval))s.")
        workflow.sleep(Self.pollInterval)
        continue
      }
      let now = workflow.now()
      let queued = jobs.filter { $0.status == "queued" }
      if queued.isEmpty {
        let elapsed = now.timeIntervalSince(start)
        if !jobs.isEmpty {
          let states = jobs.map(\.status).sorted().joined(separator: ", ")
          workflow.log("GitHub reports \(states) for \(poolLabel).")
          return
        }
        if sawJob || elapsed >= Self.appearanceGrace {
          workflow.log("GitHub does not list a job for \(poolLabel). The watcher will stop.")
          return
        }
        workflow.log("GitHub has not listed a job for \(poolLabel) after \(Int(elapsed))s.")
        workflow.sleep(Self.pollInterval)
        continue
      }
      sawJob = true
      let formatter = ISO8601DateFormatter()
      let dates = queued.compactMap(\.createdAt).compactMap(formatter.date)
      guard let oldest = dates.min() else {
        throw CIWorkflowSupport.Failure("GitHub omitted the queue creation time for \(poolLabel).")
      }
      let age = now.timeIntervalSince(oldest)
      let remaining = timeout - age
      if remaining <= 0 {
        workflow.log("The job on \(poolLabel) exceeded the queue timeout. Cancelling run \(runID).")
        try workflow.run("gh", ["api", "-X", "POST", "\(endpoint)/cancel"])
        return
      }
      reportQueue(poolLabel, count: queued.count, age: age, timeout: timeoutSeconds)
      workflow.sleep(min(Self.pollInterval, remaining))
    }
  }

  private func reportQueue(_ label: String, count: Int, age: TimeInterval, timeout: Int) {
    let waited = Int(max(0, age))
    let subject = count == 1 ? "One job is" : "\(count) jobs are"
    workflow.log(
      "\(subject) waiting for \(label) in this run. "
        + "The oldest job has waited \(waited)s. It times out in \(timeout - waited)s.")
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
