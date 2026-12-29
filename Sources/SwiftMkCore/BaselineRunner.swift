//
//  BaselineRunner.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-25.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - BaselineRunner

/// Drive baseline updates per component. Port of `scripts/swift-mk-baseline.sh`.
public enum BaselineRunner {
  enum RunnerError: Error, Equatable {
    case scanFailed(String)
    case unsupportedComponent(String)
  }

  public static func mode() -> BaselineMode {
    BaselineMode(argument: Env.get("BASELINE_UPDATE_MODE", "sync")) ?? .sync
  }

  static func tokenGatePasses() -> Bool {
    TokenGate.passesNative(
      confirmValue: Env.get("BASELINE_CONFIRM"),
      tokenValue: Env.get("BASELINE_TOKEN"),
      tokenCommandOverride: Env.get("BASELINE_TOKEN_CMD")
    )
  }

  static func tokenGateRefusalMessage() -> String {
    "baseline: refused: token gate not satisfied (set BASELINE_CONFIRM and BASELINE_"
      + "TOKEN); no baseline was written"
  }

  static func tokenGatePassesOrReportsRefusal() -> Bool {
    guard tokenGatePasses() else {
      Output.logError(tokenGateRefusalMessage())
      return false
    }
    return true
  }

  static func captureStructuredFindings(
    label: String,
    rawPath: String,
    findingsPath: String,
    context: PathContext
  ) throws -> [Finding] {
    switch label {
    case "swiftlint":
      return try completed(SwiftlintScan(context: context, rawPath: rawPath).style)
    case "swiftlint-complexity":
      return try completed(SwiftlintScan(context: context, rawPath: rawPath).complexity)
    case "periphery":
      return captureDeadcodeFindings(
        rawPath: rawPath,
        findingsPath: findingsPath,
        context: context
      )
    case "swiftcheck-extra":
      return try Swiftcheck.capture(context: context)
    default:
      throw RunnerError.unsupportedComponent(label)
    }
  }

  /// A baseline must not accept a failure of SwiftLint itself.
  private static func completed(_ findings: [Finding]) throws -> [Finding] {
    if let failure = findings.first(where: SwiftlintCapture.isToolFailure) {
      throw RunnerError.scanFailed(failure.message)
    }
    return findings
  }

  private static func captureScope(
    rule: String, rawPath: String, context: PathContext
  ) throws -> [Finding] {
    guard !rule.isEmpty else {
      return try completed(SwiftlintScan(context: context, rawPath: rawPath).style)
    }
    return try completed(
      Lint.captureSwiftlintStructured(rawPath: rawPath, onlyRules: [rule], context: context))
  }

  private static func captureDeadcodeFindings(
    rawPath: String,
    findingsPath: String,
    context: PathContext
  ) -> [Finding] {
    Lint.captureDeadcode(rawPath: rawPath, findingsPath: findingsPath, context: context)
    return LintFileList.dropGenerated(
      Lint.parseDeadcodeFindings(findingsPath: findingsPath, context: context))
  }

  @discardableResult
  public static func updateSwiftlint(
    mode: BaselineMode, context: PathContext
  ) throws -> BaselineUpdateStats? {
    guard tokenGatePassesOrReportsRefusal() else { return nil }
    _ = Lint.runTools(context: context)
    return try writeFrom(
      swiftlintComponent(),
      capture: { raw, findings in
        try captureStructuredFindings(
          label: "swiftlint",
          rawPath: raw,
          findingsPath: findings,
          context: context
        )
      },
      mode: mode
    )
  }

  @discardableResult
  public static func updateComplexity(
    mode: BaselineMode, context: PathContext
  ) throws -> BaselineUpdateStats? {
    guard tokenGatePassesOrReportsRefusal() else { return nil }
    _ = Lint.runTools(context: context)
    let component = complexityComponent()
    return try writeFrom(
      component,
      capture: { raw, findings in
        try captureStructuredFindings(
          label: "swiftlint-complexity",
          rawPath: raw,
          findingsPath: findings,
          context: context
        )
      },
      mode: mode
    )
  }

  @discardableResult
  public static func updateDeadcode(
    mode: BaselineMode, context: PathContext
  ) throws -> BaselineUpdateStats? {
    guard tokenGatePassesOrReportsRefusal() else { return nil }
    _ = Lint.runTools(context: context)
    let component = Component(
      label: "periphery",
      baselineEnv: "PERIPHERY_BASELINE",
      baselineDefault: ".periphery-baseline.jsonl"
    )
    return try writeFrom(
      component,
      capture: { raw, findings in
        try captureStructuredFindings(
          label: "periphery",
          rawPath: raw,
          findingsPath: findings,
          context: context
        )
      },
      mode: mode
    )
  }

  @discardableResult
  public static func updateSwiftcheck(
    mode: BaselineMode, context: PathContext
  ) throws -> BaselineUpdateStats? {
    guard tokenGatePassesOrReportsRefusal() else { return nil }
    let component = Component(
      label: "swiftcheck-extra",
      baselineEnv: "SWIFTCHECK_EXTRA_BASELINE",
      baselineDefault: ".swiftcheck-extra-baseline.jsonl"
    )
    return try writeFrom(
      component,
      capture: { raw, findings in
        try captureStructuredFindings(
          label: "swiftcheck-extra",
          rawPath: raw,
          findingsPath: findings,
          context: context
        )
      },
      mode: mode
    )
  }

  /// Token-gated scoped swiftlint baseline. Refuses to run unscoped.
  @discardableResult
  public static func updateSwiftlintScope(
    mode: BaselineMode, context: PathContext
  ) throws -> BaselineUpdateStats? {
    let scope = Scope.swiftlintPattern()
    guard !scope.isEmpty else {
      Output.log(
        "swiftlint scope baseline: set RULE=<id> or SWIFTLINT_BASELINE_SCOPE_PATTERN")
      return nil
    }
    guard tokenGatePassesOrReportsRefusal() else { return nil }
    _ = Lint.runTools(context: context)
    let rule = Env.get("RULE")
    return try writeFrom(
      scopedComponent(scope: scope, rule: rule),
      capture: { raw, _ in
        try captureScope(rule: rule, rawPath: raw, context: context)
      },
      mode: mode
    )
  }

  /// Token-free, scope-limited swiftlint baseline used by the notice rollout.
  @discardableResult
  public static func autoBaselineSwiftlintScope(
    context: PathContext
  ) throws -> BaselineUpdateStats? {
    let scope = Scope.swiftlintPattern()
    guard !scope.isEmpty else {
      Output.log("auto-baseline: missing scope; set RULE or SWIFTLINT_BASELINE_SCOPE_PATTERN")
      return nil
    }
    _ = Lint.runTools(context: context)
    let rule = Env.get("RULE")
    return try writeFrom(
      scopedComponent(scope: scope, rule: rule),
      capture: { raw, _ in
        try captureScope(rule: rule, rawPath: raw, context: context)
      },
      mode: .sync
    )
  }

  private static func append(_ value: BaselineUpdateStats?, to stats: inout [BaselineUpdateStats]) {
    guard let value else { return }
    stats.append(value)
  }

  private static func updateAll(mode: BaselineMode, context: PathContext) throws {
    guard tokenGatePassesOrReportsRefusal() else { return }
    var stats: [BaselineUpdateStats] = []
    append(try updateSwiftlint(mode: mode, context: context), to: &stats)
    append(try updateComplexity(mode: mode, context: context), to: &stats)
    append(try updateDeadcode(mode: mode, context: context), to: &stats)
    append(try updateSwiftcheck(mode: mode, context: context), to: &stats)
    BaselineReport.renderRollup(stats)
  }

  public static func update(component: String, context: PathContext) throws {
    let mode = self.mode()
    switch component {
    case "all":
      try updateAll(mode: mode, context: context)
    case "swiftlint":
      if let value = try updateSwiftlint(mode: mode, context: context) {
        BaselineReport.renderSingle(value)
      }
    case "complexity":
      if let value = try updateComplexity(mode: mode, context: context) {
        BaselineReport.renderSingle(value)
      }
    case "deadcode":
      if let value = try updateDeadcode(mode: mode, context: context) {
        BaselineReport.renderSingle(value)
      }
    case "swiftcheck-extra":
      if let value = try updateSwiftcheck(mode: mode, context: context) {
        BaselineReport.renderSingle(value)
      }
    case "swiftlint-scope":
      if let value = try updateSwiftlintScope(mode: mode, context: context) {
        BaselineReport.renderSingle(value)
      }
    case "auto-baseline-scope":
      if let value = try autoBaselineSwiftlintScope(context: context) {
        BaselineReport.renderSingle(value)
      }
    default:
      Output.emitStandardError("baseline: unknown component \(component)\n")
    }
  }
}
