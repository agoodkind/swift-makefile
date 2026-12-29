//
//  CIDetectChanges.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CIDetectChanges

package struct CIDetectChanges {
  let workflow: CIWorkflowSupport
  private let detect: ([String: String]) throws -> Bool

  package init() {
    self.init(workflow: CIWorkflowSupport(), detect: Self.classify)
  }

  init(workflow: CIWorkflowSupport, detect: @escaping ([String: String]) throws -> Bool) {
    self.workflow = workflow
    self.detect = detect
  }

  package func run() throws {
    let changed: Bool
    do {
      changed = try detect(context())
    } catch {
      Output.warning("Change detection failed: \(error). Running full CI.")
      changed = true
    }
    let run = changed || workflow.value("SKIP_UNCHANGED") == "false"
    try workflow.write([("changed", String(changed)), ("run", String(run))])
  }

  private func context() throws -> [String: String] {
    let event = try workflow.value("GITHUB_EVENT_NAME") ?? workflow.require("SWIFT_MK_EVENT_NAME")
    let pull = event == "pull_request"
    let head = try (pull ? workflow.value("PR_HEAD_SHA") : nil) ?? workflow.require("GITHUB_SHA")
    let branch = try workflow.value("GITHUB_BASE_REF") ?? workflow.require("REPO_DEFAULT_BRANCH")
    let ref = try workflow.value("GITHUB_HEAD_REF") ?? workflow.require("GITHUB_REF_NAME")
    var context = [
      "SWIFT_MK_EVENT_NAME": event, "SWIFT_MK_DIFF_HEAD": head,
      "SWIFT_MK_DEFAULT_BRANCH": branch, "SWIFT_MK_REF_NAME": ref,
      "SWIFT_MK_LOG_LEVEL": workflow.value("CI_DIAGNOSTICS") == "true" ? "debug" : "info",
    ]
    if pull, let base = workflow.value("PR_BASE_SHA") {
      Output.debug("ci: resolving the pull request merge base")
      let output = try workflow.run("git", ["merge-base", base, head])
      // Select the detector's explicit range when GitHub supplies both PR commits.
      context["SWIFT_MK_REF_NAME"] = branch
      context["SWIFT_MK_DIFF_BASE"] = output.trimmingCharacters(in: .whitespacesAndNewlines)
    } else if !pull {
      context["SWIFT_MK_DIFF_BASE"] =
        workflow.value("SWIFT_MK_DIFF_BASE")
        ?? workflow.value("GITHUB_EVENT_BEFORE")
    }
    return context
  }

  // CiChanged reads its inputs from the process environment for this CLI invocation.
  private static func classify(_ context: [String: String]) throws -> Bool {
    for (key, value) in context {
      guard setenv(key, value, 1) == 0 else {
        throw CIWorkflowSupport.Failure("Cannot set \(key).")
      }
    }
    let decision = CiChanged.decideWithinDeadline()
    Output.report("ci detect-changes: \(decision.reason)")
    return !decision.families.isEmpty
  }
}
