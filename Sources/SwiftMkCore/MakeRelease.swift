//
//  MakeRelease.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - MakeRelease

enum MakeRelease {
  private static var directory: URL {
    URL(fileURLWithPath: Env.get("SWIFT_MK_DIST_DIR", "dist"), isDirectory: true)
  }

  static func prepareDirectory() -> Bool {
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      return true
    } catch {
      Output.error("release-build: could not create \(directory.path): \(error)")
      return false
    }
  }

  private static func artifacts() -> [String] {
    do {
      let files = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
      return files.map(\.path).sorted()
    } catch {
      Output.error("release: could not read \(directory.path): \(error)")
      return []
    }
  }

  static func hasArtifacts() -> Bool {
    guard !artifacts().isEmpty else {
      Output.error("release-build: SWIFT_MK_RELEASE_BUILD_CMD left \(directory.path) empty.")
      return false
    }
    return true
  }

  static func metadata() throws -> Int32 {
    if Env.get("RELEASE_TRACK").isEmpty, !Env.get("SWIFT_MK_RELEASE_META_CMD").isEmpty {
      return MakeTarget.projectCommand("SWIFT_MK_RELEASE_META_CMD")
    }
    let version = try VersionMeta.resolve()
    let output = """
      tag=\(version.tag)
      release_tag=\(version.tag)
      release_track=\(version.track?.rawValue ?? "")
      artifact_version=\(version.artifact)
      build_version=\(version.build)
      marketing_version=\(version.marketing)
      """
    let destination = Env.get("GITHUB_OUTPUT")
    if destination.isEmpty {
      Output.log(output)
    } else {
      let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: destination))
      try handle.seekToEnd()
      try handle.write(contentsOf: Data((output + "\n").utf8))
      try handle.close()
    }
    return 0
  }

  static func publish() -> Int32 {
    let tag = Env.get("RELEASE_TAG")
    let track = Env.get("RELEASE_TRACK")
    guard !tag.isEmpty, !tag.hasPrefix("-") else {
      Output.error("release-publish: set RELEASE_TAG to a release tag.")
      return 1
    }
    guard ["", "prerelease", "stable"].contains(track) else {
      Output.error("release-publish: set RELEASE_TRACK to prerelease or stable.")
      return 1
    }
    let files = artifacts()
    guard !files.isEmpty else {
      Output.error("release-publish: build release artifacts in \(directory.path) first.")
      return 1
    }
    var source = Env.get("RELEASE_SOURCE_SHA", Env.get("GITHUB_SHA"))
    if source.isEmpty {
      let head = Shell.run("git", ["rev-parse", "HEAD"])
      guard head.status == 0 else {
        Output.error("git rev-parse exited \(head.status): \(head.combined)")
        return head.status
      }
      source = head.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var arguments = ["release", "create", tag, "--target", source, "--title", tag]
    arguments += ["--notes", "Automated release for \(source)"]
    if track == "prerelease" { arguments.append("--prerelease") }
    let status = Shell.runForwardingOutput("gh", arguments + files)
    guard status == 0 else {
      Output.error("gh release create exited \(status)")
      return status
    }
    return MakeTarget.projectCommand("SWIFT_MK_RELEASE_PUBLISH_EXTRA_CMD", optional: true)
  }
}
