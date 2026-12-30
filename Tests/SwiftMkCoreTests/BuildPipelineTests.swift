//
//  BuildPipelineTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - BuildPipelineTests

enum BuildPipelineTests {
  @Test
  static func compilesAndSignsInsideTheLockAfterLint() {
    let recording = Recording()
    #expect(recording.run() == 0)
    #expect(
      recording.events == [
        "settings: build", "generate", "configure", "proof", "lint", "lock",
        "compile project", "sign", "verify", "unlock",
      ])
  }

  @Test
  static func rejectsLintFailuresBeforeLockingOrCompiling() {
    let recording = Recording()
    #expect(recording.run(clean: false) == 1)
    #expect(recording.events == ["settings: build", "generate", "configure", "proof", "lint"])
  }

  @Test
  static func aVerifiedRunStillRejectsMissingSettings() {
    let recording = Recording()
    #expect(recording.run(configured: false, verified: true) == 1)
    #expect(recording.events == ["settings: build"])
  }

  @Test
  static func verifiedRunSkipsLintAndReturnsCompilerFailureWithoutSigning() {
    let recording = Recording()
    #expect(recording.run(verified: true, result: 17) == 17)
    #expect(
      recording.events == [
        "settings: build", "generate", "configure", "proof", "lock", "compile project", "unlock",
      ])
  }

  @Test(arguments: ["deploy", "install"])
  static func deploymentRequiresASuccessfulBuild(_ target: String) {
    let failed = Recording()
    #expect(failed.run(clean: false, deployment: target) == 1)
    #expect(failed.events.last == "lint")
    let passed = Recording()
    #expect(passed.run(deployment: target) == 0)
    #expect(passed.events.suffix(4) == ["sign", "verify", "unlock", "deploy"])
  }

  @Test
  static func verificationChecksDeclaredProductsAndReleaseChecksArtifacts() {
    TestGlobalLock.withLock {
      let saved = Environment.snapshot(["SWIFT_VERIFY_BUILD_CMD"])
      defer { saved.restore() }
      setenv("SWIFT_VERIFY_BUILD_CMD", "compile tests", 1)
      let verification = Recording()
      #expect(verification.run(kind: .verifyBuild) == 0)
      #expect(verification.events.suffix(3) == ["compile tests", "products", "unlock"])
    }
    let release = Recording()
    #expect(release.run(kind: .release) == 0)
    #expect(release.events.suffix(4) == ["prepare", "compile project", "artifacts", "unlock"])
  }

  @Test
  static func qualityDoesNotRequireSigningSettings() {
    let recording = Recording()
    #expect(recording.run(configured: false, kind: .verifyQuality) == 0)
    #expect(recording.events == ["generate", "quality"])
  }

  @Test
  static func prepareWithoutRequiredSettingsResolvesGenerateCommand() {
    TestGlobalLock.withLock {
      let keys = [
        "SWIFT_MK_REQUIRED_SETTINGS", "DEVELOPMENT_TEAM", "SWIFT_XCODE_GENERATOR",
        "SWIFT_XCODE_SCHEME", "SWIFT_XCODE_WORKSPACE", "SWIFT_GENERATE_CMD", "SWIFT_MK_BIN",
      ]
      let saved = Dictionary(
        uniqueKeysWithValues: keys.map { ($0, ProcessInfo.processInfo.environment[$0]) })
      defer {
        for (key, value) in saved {
          if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
      }
      setenv("SWIFT_MK_REQUIRED_SETTINGS", "DEVELOPMENT_TEAM", 1)
      unsetenv("DEVELOPMENT_TEAM")
      setenv("SWIFT_XCODE_GENERATOR", "tuist", 1)
      setenv("SWIFT_XCODE_SCHEME", "SampleApp", 1)
      setenv("SWIFT_XCODE_WORKSPACE", "SampleApp.xcworkspace", 1)
      unsetenv("SWIFT_GENERATE_CMD")
      setenv("SWIFT_MK_BIN", "/tmp/swift-mk", 1)

      #expect(BuildSettings.prepare("generate", requireSettings: false))
      #expect(Env.get("SWIFT_GENERATE_CMD").contains("toolchain generate --generator 'tuist'"))
    }
  }

  private final class Recording {
    var events: [String] = []

    func run(
      configured: Bool = true, clean: Bool = true, verified: Bool = false, result: Int32 = 0,
      kind: BuildPipeline.Kind = .build, deployment: String? = nil
    ) -> Int32 {
      let steps = BuildPipeline.Steps(
        settings: { target in
          self.events.append("settings: " + target)
          return configured
        },
        generate: {
          self.events.append("generate")
          return true
        },
        configureSigning: {
          self.events.append("configure")
          return true
        },
        verifiedRun: {
          self.events.append("proof")
          return verified
        },
        lint: {
          self.events.append("lint")
          return clean
        },
        lock: { action in
          self.events.append("lock")
          defer { self.events.append("unlock") }
          return action()
        },
        compile: { command in
          self.events.append(command)
          return result
        },
        sign: {
          self.events.append("sign")
          return true
        },
        verify: {
          self.events.append("verify")
          return true
        },
        verifyProducts: {
          self.events.append("products")
          return true
        },
        prepareRelease: {
          self.events.append("prepare")
          return true
        },
        hasArtifacts: {
          self.events.append("artifacts")
          return true
        },
        quality: {
          self.events.append("quality")
          return 0
        })
      let pipeline = BuildPipeline(command: "compile project", steps: steps)
      if let deployment {
        return MakeTarget.project(deployment, pipeline: pipeline) {
          self.events.append("deploy")
          return 0
        }
      }
      return pipeline.run(kind)
    }
  }
}
