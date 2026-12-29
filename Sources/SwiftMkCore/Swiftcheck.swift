//
//  Swiftcheck.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-25.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import SwiftCheckCore

// MARK: - Swiftcheck

/// Runs the `swiftcheck-extra` rules over app files.
public enum Swiftcheck {
  enum ScanError: Error, CustomStringConvertible {
    case fileSelection
    case unknownRule(String)

    var description: String {
      switch self {
      case .fileSelection:
        return "swift-mk could not select the files."
      case .unknownRule(let name):
        return "SWIFTCHECK_EXTRA_FLAGS contains an unknown rule: \(name)"
      }
    }
  }

  private static let toolName = "swiftcheck-extra"

  /// Reads `SWIFTCHECK_EXTRA_FLAGS`. An empty setting enables every rule.
  private static func enabledRules() throws -> Set<Rule> {
    var rules: Set<Rule> = []
    for flag in Env.words(Env.get("SWIFTCHECK_EXTRA_FLAGS")) {
      var name = flag
      if name.hasPrefix("-") {
        name.removeFirst()
      }
      guard let rule = Rule(rawValue: name) else {
        throw ScanError.unknownRule(name)
      }
      rules.insert(rule)
    }
    if rules.isEmpty {
      return Set(Rule.allCases)
    }
    return rules
  }

  static func findings(in files: [String], context: PathContext) throws -> [Finding] {
    Output.debug("swiftcheck-extra: analyzing \(files.count) file(s)")
    let rules = try enabledRules()
    let filter = ExcludeFilter.fromEnvironment()
    let targets = filter.filterTargets(files)
    // `scan` reads the whole working directory when the list is empty.
    guard !targets.isEmpty else {
      return []
    }
    let violations = try scan(paths: targets, enabledRules: rules)
    return filter.filterFindings(
      violations.map { violation in
        Finding(
          tool: toolName,
          ruleId: violation.rule.rawValue,
          file: Findings.normalizePath(violation.path, context),
          line: violation.line,
          column: violation.column,
          severity: .warning,
          message: violation.message
        )
      })
  }

  static func capture(context: PathContext) throws -> [Finding] {
    guard let files = LintFileList.selected(context: context) else {
      throw ScanError.fileSelection
    }
    Output.debug("swiftcheck-extra: skipping \(files.tests.count) test file(s)")
    return try findings(in: files.app, context: context)
  }

  @discardableResult
  public static func runGate(context: PathContext) -> Bool {
    Output.debug("swiftcheck-extra: running gate")
    let findings: [Finding]
    do {
      findings = try capture(context: context)
    } catch {
      Output.log("swiftcheck-extra: FAILED")
      Output.log("  \(error)")
      Baseline.recordFailedGate(toolName)
      return false
    }
    return StructuredGate.run(
      gateName: toolName,
      findings: findings,
      baselinePath: Env.get("SWIFTCHECK_EXTRA_BASELINE", ".swiftcheck-extra-baseline.jsonl"),
      remediation: Lint.remediation
    )
  }
}
