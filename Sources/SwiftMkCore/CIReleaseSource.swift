//
//  CIReleaseSource.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CIReleaseSource

package struct CIReleaseSource {
  private struct Reference: Decodable {
    let ref: String
  }

  private let workflow: CIWorkflowSupport

  package init() { self.init(workflow: CIWorkflowSupport()) }
  init(workflow: CIWorkflowSupport) { self.workflow = workflow }

  package func run() throws {
    let track = try resolveTrack()
    let source = try workflow.require("GITHUB_SHA")
    // VersionMeta computes the prerelease tag from the workflow run number and time.
    let tag = try track == .stable ? stableTag() : ""
    try workflow.write([
      ("enabled", String(track != nil)), ("release_track", track?.rawValue ?? ""),
      ("source_sha", source), ("release_tag", tag),
    ])
  }

  private func resolveTrack() throws -> VersionMeta.ReleaseTrack? {
    let merge = workflow.value("RELEASE_ON_MERGE") ?? "manual"
    guard merge == "manual" || VersionMeta.ReleaseTrack(rawValue: merge) != nil else {
      throw CIWorkflowSupport.Failure("Set RELEASE_ON_MERGE to manual, prerelease, or stable.")
    }
    var track = workflow.value("RELEASE_TRACK")
    switch try workflow.require("GITHUB_EVENT_NAME") {
    case "pull_request":
      return .prerelease
    case "workflow_dispatch":
      track = track ?? "stable"
    case "push":
      if try workflow.require("GITHUB_REF") == "refs/heads/main" {
        if merge == "manual" { return nil }
        track = merge
      }
    default:
      break
    }
    guard let track, let resolved = VersionMeta.ReleaseTrack(rawValue: track) else {
      throw CIWorkflowSupport.Failure("Set RELEASE_TRACK to prerelease or stable.")
    }
    return resolved
  }

  private func stableTag() throws -> String {
    let repo = try workflow.require("GITHUB_REPOSITORY")
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yy.M.d"
    let base = formatter.string(from: workflow.now())
    Output.debug("ci: listing Git tags that start with \(base)")
    let body = try workflow.run(
      "gh",
      [
        "api", "--paginate", "--slurp", "repos/\(repo)/git/matching-refs/tags/\(base)",
      ])
    let refs = Set(try workflow.decode([[Reference]].self, from: body).joined().map(\.ref))
    var revision = 0
    while true {
      let tag = revision == 0 ? base : "\(base)-r\(revision)"
      if !refs.contains("refs/tags/\(tag)"), try !releaseExists(tag: tag, repo: repo) {
        return tag
      }
      revision += 1
    }
  }

  private func releaseExists(tag: String, repo: String) throws -> Bool {
    Output.debug("ci: checking for a release with tag \(tag)")
    do {
      try workflow.run("gh", ["release", "view", tag, "--repo", repo, "--json", "tagName"])
      return true
    } catch let error as CIWorkflowSupport.Failure {
      guard error.description.contains("release not found") else { throw error }
      return false
    }
  }
}
