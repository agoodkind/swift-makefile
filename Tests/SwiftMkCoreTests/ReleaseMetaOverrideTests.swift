//
//  ReleaseMetaOverrideTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-07-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ReleaseMetaOverrideTests

enum ReleaseMetaOverrideTests {
  @Test
  static func usesOverrideWhenTrackIsEmpty() {
    let result = run(track: "", tag: "")
    #expect(result.status == 0, "\(result)")
    #expect(result.stdout == "custom metadata\n")
  }

  @Test(arguments: ["stable", "prerelease"])
  static func explicitTrackUsesReleaseMetadata(_ track: String) {
    let tag = track == "stable" ? "26.12.27" : "26.12.27-pre.202612271200+abc123"
    let result = run(track: track, tag: tag)
    #expect(result.status == 0, "\(result)")
    let lines = result.stdout.components(separatedBy: .newlines)
    #expect(lines.contains("release_track=\(track)"))
    #expect(lines.contains("release_tag=\(tag)"))
    #expect(!lines.contains("custom metadata"))
  }

  private static func run(track: String, tag: String) -> Shell.Result {
    TestGlobalLock.withLock {
      Shell.run(
        BootstrapTests.engine.path,
        ["make", "release-meta"],
        environment: [
          "GITHUB_OUTPUT": "",
          "GITHUB_RUN_NUMBER": "123",
          "RELEASE_TAG": tag,
          "RELEASE_TRACK": track,
          "CURRENT_PROJECT_VERSION": "",
          "MARKETING_VERSION": "",
          "SWIFT_MK_RELEASE_META_CMD": "/usr/bin/printenv FIXTURE_METADATA",
          "FIXTURE_METADATA": "custom metadata",
        ])
    }
  }
}
