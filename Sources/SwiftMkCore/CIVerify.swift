//
//  CIVerify.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CIVerify

package struct CIVerify {
  private enum Stage: String, CaseIterable {
    case quality = "Quality"
    case build = "Build"
    case tests = "Tests"
    case release = "Release"
  }

  private enum Conclusion: String {
    case success
    case skipped
    case failure
    case cancelled

    var state: String {
      switch self {
      case .success, .skipped: return "success"
      case .failure: return "failure"
      case .cancelled: return "error"
      }
    }
  }

  private let workflow: CIWorkflowSupport

  package init() { self.init(workflow: CIWorkflowSupport()) }
  init(workflow: CIWorkflowSupport) { self.workflow = workflow }

  package func run() throws {
    let staged = workflow.value("RELEASE_DRY_RUN") == "true"
    if staged {
      Output.debug("ci: starting a new stage record")
      let path = try workflow.require("STAGE_STATE_FILE")
      try Data().write(to: URL(fileURLWithPath: path), options: .atomic)
    }
    if let target = workflow.value("SETUP_TARGET") {
      try workflow.make(target: target, provisioning: true)
    }
    guard staged else {
      try workflow.make(target: "verify")
      return
    }
    let endpoint = try statusEndpoint()
    let path = try workflow.require("STAGE_STATE_FILE")
    let stages: [(Stage, String)] = [
      (.quality, "verify-quality"), (.build, "verify-build"), (.tests, "verify-test"),
    ]
    for (stage, target) in stages {
      try workflow.make(target: target)
      try workflow.append(path, stage.rawValue + "\n")
      publish(stage, .success, endpoint: endpoint)
    }
  }

  package func finalize() throws {
    let endpoint = try statusEndpoint()
    let path = try workflow.require("STAGE_STATE_FILE")
    let completed = try completedStages(path)
    var result: Conclusion =
      workflow.value("TARGETS_OUTCOME") == "cancelled" ? .cancelled : .failure
    for stage in Stage.allCases where !completed.contains(stage.rawValue) {
      if stage == .release, completed.contains(Stage.tests.rawValue) {
        result = releaseConclusion()
      }
      publish(stage, result, endpoint: endpoint)
      result = .cancelled
    }
  }

  package func publishSkipped() throws {
    let endpoint = try statusEndpoint()
    for stage in Stage.allCases { publish(stage, .skipped, endpoint: endpoint) }
  }

  private func completedStages(_ path: String) throws -> Set<String> {
    // Setup can fail before the verification step creates the file.
    guard FileManager.default.fileExists(atPath: path) else { return [] }
    let contents = try String(contentsOfFile: path, encoding: .utf8)
    return Set(contents.split(whereSeparator: \.isNewline).map(String.init))
  }

  private func releaseConclusion() -> Conclusion {
    guard workflow.value("SIGN_RELEASE") == "true" else { return .skipped }
    switch workflow.value("RELEASE_OUTCOME") {
    case "success": return .success
    case "cancelled": return .cancelled
    default: return .failure
    }
  }

  private func statusEndpoint() throws -> String {
    let repository = try workflow.require("GITHUB_REPOSITORY")
    let head = try workflow.value("PR_HEAD_SHA") ?? workflow.require("GITHUB_SHA")
    return "repos/\(repository)/statuses/\(head)"
  }

  private func publish(_ stage: Stage, _ result: Conclusion, endpoint: String) {
    Output.debug("ci: reporting \(stage.rawValue) as \(result.rawValue)")
    do {
      try workflow.run(
        "gh",
        [
          "api", endpoint, "--method", "POST",
          "--raw-field", "context=\(stage.rawValue)",
          "--raw-field", "state=\(result.state)",
          "--raw-field", "description=\(result.rawValue)",
        ])
    } catch {
      // GitHub can deny status updates for pull requests from forks.
      Output.warning("GitHub could not report \(stage.rawValue). Keeping the stage result.")
    }
  }
}
