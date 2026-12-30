//
//  CIRunnerPlan.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CIRunnerPlan

package struct CIRunnerPlan {
  private struct Capacity: Decodable {
    let available: Bool
    let hostedFree: Bool

    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      available = try values.decode(Bool.self, forKey: .available)
      hostedFree = try values.decodeIfPresent(Bool.self, forKey: .hostedFree) ?? true
    }

    enum CodingKeys: String, CodingKey {
      case available
      case hostedFree = "hosted_free"
    }
  }

  private static let pollInterval: TimeInterval = 15
  private static let waitLimit: TimeInterval = 1_800
  private let workflow: CIWorkflowSupport

  package init() { workflow = CIWorkflowSupport() }
  init(workflow: CIWorkflowSupport) { self.workflow = workflow }

  private var fork: Bool { workflow.value("IS_FORK_PR") == "true" }

  package func run() throws {
    let run =
      (workflow.value("RUN") ?? "true") == "true"
      && (workflow.value("UPSTREAM_RESULT") ?? "success") == "success"
    let dryRun = workflow.value("RELEASE_DRY_RUN") == "true"
    let actor = workflow.value("GITHUB_ACTOR") ?? workflow.value("ACTOR")
    let sign = dryRun && !fork && actor != "dependabot[bot]"
    let importCert = run && (!dryRun || sign) && workflow.value("IMPORT_SIGNING_CERT") == "true"
    let timeout =
      sign
      ? workflow.value("RELEASE_TIMEOUT_MINUTES") ?? "90"
      : workflow.value("TIMEOUT_MINUTES") ?? "60"
    guard let minutes = Int(timeout), minutes > 0 else {
      throw CIWorkflowSupport.Failure("Set the runner timeout to a positive number of minutes.")
    }
    var label = "ubuntu-latest"
    var display = "Skipped"
    var pool = false
    if run {
      pool = try usePool()
      label = try workflow.require(pool ? "POOL_LABEL" : "HOSTED_LABEL")
      display = pool ? "Self-hosted" : "GitHub-hosted"
    }
    try workflow.write([
      ("run", String(run)), ("label", label), ("display", display), ("on_pool", String(pool)),
      ("timeout_minutes", String(minutes)), ("sign_release", String(sign)),
      ("import_signing_cert", String(importCert)),
    ])
  }

  private func usePool() throws -> Bool {
    guard !fork, workflow.value("FORCE_HOSTED") != "true",
      let url = workflow.value("CAPACITY_URL")
    else { return false }
    if workflow.value("FORCE_POOL") == "true" { return true }
    let repo = try workflow.value("REPO") ?? workflow.require("GITHUB_REPOSITORY")
    let runID = try workflow.value("RUN_ID") ?? workflow.require("GITHUB_RUN_ID")
    let timeout = try workflow.seconds("POOL_WAIT_TIMEOUT", default: Self.waitLimit)
    let deadline = workflow.now().addingTimeInterval(timeout)
    while true {
      do {
        let capacity = try query(url: url, repo: repo, runID: runID)
        if capacity.available { return true }
        if capacity.hostedFree { return false }
      } catch {
        workflow.log("The capacity check failed. Using a hosted runner.")
        return false
      }
      let remaining = deadline.timeIntervalSince(workflow.now())
      guard remaining > 0 else {
        workflow.log("Both pools stayed busy. Using a hosted runner.")
        return false
      }
      workflow.sleep(min(Self.pollInterval, remaining))
    }
  }

  private func query(url: String, repo: String, runID: String) throws -> Capacity {
    Output.debug("ci: checking runner capacity for run \(runID)")
    var arguments = [
      "--silent", "--show-error", "--fail-with-body", "--max-time", "5", "--get",
      "--data-urlencode", "repo=\(repo)", "--data-urlencode", "run_id=\(runID)",
    ]
    var input: String?
    if let token = workflow.value("CAPACITY_TOKEN") ?? workflow.value("LOCAL_POOL_CAPACITY_TOKEN") {
      arguments += ["--header", "@-"]
      input = "Authorization: Bearer \(token)\n"
    }
    let body = try workflow.run("curl", arguments + ["--url", url], input: input)
    return try workflow.decode(Capacity.self, from: body)
  }
}
