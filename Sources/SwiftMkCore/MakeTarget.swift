//
//  MakeTarget.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - MakeTarget

public enum MakeTarget {
  private typealias Check = (PathContext) -> Bool

  private static var checks: [String: Check] {
    [
      "lint": Lint.runLint, "check": Lint.runLint, "lint-tools": Lint.runTools,
      "quality-guard": Lint.runQualityGuard, "lint-swiftlint": Lint.runSwiftlint,
      "lint-swiftlint-scope": Lint.runSwiftlintScope, "lint-complexity": Lint.runComplexity,
      "lint-format": Lint.runFormat, "lint-deadcode": Lint.runDeadcode,
      "lint-targets": TargetMembership.run, "swiftcheck-extra": Swiftcheck.runGate,
      "lint-files": Lint.runLintFiles, "lint-diff": Lint.runLintDiff, "fmt": Lint.runFmt,
      "audit": Lint.runAudit, "log-audit": Lint.runLogAudit, "test": Lint.runTest,
      "build-check": Lint.runBuildCheck,
    ]
  }

  private static let components = [
    "baseline": "all", "lint-swiftlint-baseline": "swiftlint",
    "lint-swiftlint-baseline-scope": "swiftlint-scope",
    "lint-complexity-baseline": "complexity", "lint-deadcode-baseline": "deadcode",
    "swiftcheck-extra-baseline": "swiftcheck-extra",
  ]

  private static let modes = [
    "-accept-new": "accept-new", "-add-new": "accept-new", "-prune-fixed": "prune-fixed",
    "-remove-fixed": "prune-fixed",
  ]

  public static func run(_ target: String) throws -> Int32 {
    if let result = try utility(target) { return result }
    return try runProjectTarget(target)
  }

  private static func utility(_ target: String) throws -> Int32? {
    if target == "help" {
      guard let data = LintResources.embedded("help.txt"),
        let help = String(bytes: data, encoding: .utf8)
      else {
        Output.error("swift-mk: the engine does not contain its help text.")
        return 1
      }
      Output.emitStandardOutput(help)
      return 0
    }
    if let status = MakeMaintenance.run(target) { return status }
    if target == "release-meta" { return try MakeRelease.metadata() }
    if target == "release-publish" { return MakeRelease.publish() }
    if target == "swift-mk-bin" { return 0 }
    if target == "swift-mk-notice" {
      Notice.run(context: .current())
      return 0
    }
    return nil
  }

  private static func runProjectTarget(_ target: String) throws -> Int32 {
    Output.debug("make: selecting the project command for \(target)")
    if let kind = BuildPipeline.Kind(rawValue: target) {
      return BuildPipeline().run(kind)
    }
    if target == "analyze" || target == "lint-deadcode" {
      guard BuildSettings.prepare(target), Lint.generate() else { return 1 }
    }
    if let check = checks[target] {
      let tools = [
        "lint", "check", "lint-files", "lint-diff", "lint-swiftlint", "lint-swiftlint-scope", "fmt",
      ]
      if tools.contains(target), !Lint.runTools(context: .current()) {
        return 1
      }
      return check(.current()) ? 0 : 1
    }
    if let status = try baseline(target) { return status }
    return project(target, pipeline: BuildPipeline(target: target))
  }

  private static func baseline(_ target: String) throws -> Int32? {
    let suffix = modes.keys.first { target.hasSuffix($0) } ?? ""
    let name = String(target.dropLast(suffix.count))
    guard let component = components[name] else { return nil }
    setenv("BASELINE_UPDATE_MODE", modes[suffix] ?? "sync", 1)
    try BaselineRunner.update(component: component, context: .current())
    return 0
  }

  static func project(
    _ target: String,
    pipeline: BuildPipeline = BuildPipeline(),
    deploy: () -> Int32 = { projectCommand("SWIFT_DEPLOY_CMD") }
  ) -> Int32 {
    switch target {
    case "generate":
      return BuildSettings.prepare(target) && Lint.generate() ? 0 : 1
    case "verify":
      for kind in [BuildPipeline.Kind.verifyQuality, .verifyBuild, .verifyTest] {
        let status = pipeline.run(kind)
        if status != 0 { return status }
      }
      return 0
    case "analyze":
      guard Lint.runDeadcode(context: .current()) else { return 1 }
      return projectCommand("SWIFT_ANALYZE_CMD", optional: true)
    case "deploy", "install":
      let status = pipeline.run(.build)
      guard status == 0 else { return status }
      return deploy()
    case "run":
      let status = pipeline.run(.build)
      guard status == 0 else { return status }
      return projectCommand("SWIFT_RUN_CMD")
    case "release-check":
      return projectCommand("SWIFT_MK_RELEASE_CHECK_CMD", optional: true)
    case "release-snapshot":
      return releaseCommand("SWIFT_MK_RELEASE_SNAPSHOT_CMD")
    case "release":
      let status = projectCommand("SWIFT_MK_RELEASE_CHECK_CMD", optional: true)
      guard status == 0 else { return status }
      return releaseCommand("SWIFT_MK_RELEASE_CMD")
    default:
      Output.error("swift-mk: unknown target \(target). Run make help.")
      return 1
    }
  }

  private static func releaseCommand(_ name: String) -> Int32 {
    let command = Env.get(name)
    guard !command.isEmpty else {
      Output.error("release: set \(name) in the project Makefile.")
      return 1
    }
    return Build.gateAndBuild(command: command)
  }

  static func projectCommand(_ name: String, optional: Bool = false) -> Int32 {
    let command = Env.get(name)
    guard !command.isEmpty else {
      if optional { return 0 }
      Output.error("swift-mk: set \(name) in the project Makefile.")
      return 1
    }
    let status = Shell.runForwardingOutput("/bin/sh", ["-c", command])
    if status != 0 { Output.error("swift-mk: \(name) exited \(status)") }
    return status
  }
}
