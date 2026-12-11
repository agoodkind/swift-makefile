//
//  Swiftcheck+Exclude.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - ExcludeFilter

extension Swiftcheck {
  struct RuleExclusion: Equatable, Sendable {
    let ruleId: String
    let pattern: String
  }

  struct ExcludeFilter: Equatable, Sendable {
    let wholePathPatterns: [String]
    let ruleExclusions: [RuleExclusion]

    var wholePathPattern: String {
      wholePathPatterns.joined(separator: "|")
    }

    static func fromEnvironment() -> ExcludeFilter {
      parse(
        defaults: Env.get("SWIFTCHECK_EXTRA_DEFAULT_EXCLUDE_PATHS"),
        extra: Env.get("SWIFTCHECK_EXTRA_EXCLUDE_PATHS")
      )
    }

    static func parse(defaults: String, extra: String) -> ExcludeFilter {
      parse(defaults + "," + extra)
    }

    static func parse(_ raw: String) -> ExcludeFilter {
      var paths: [String] = []
      var exclusions: [RuleExclusion] = []
      for rawToken in raw.split(separator: ",", omittingEmptySubsequences: true) {
        let token = rawToken.trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty else {
          continue
        }
        if let colon = token.firstIndex(of: ":") {
          let ruleId = String(token[..<colon])
          let pattern = String(token[token.index(after: colon)...])
          if !ruleId.isEmpty, !pattern.isEmpty, isValidRuleIdentifier(ruleId) {
            exclusions.append(RuleExclusion(ruleId: ruleId, pattern: pattern))
            continue
          }
        }
        paths.append(token)
      }
      return ExcludeFilter(
        wholePathPatterns: paths,
        ruleExclusions: exclusions
      )
    }

    func filterTargets(_ targets: [String]) -> [String] {
      Text.filterExclude(targets, wholePathPattern)
    }

    func filterFindings(_ findings: [Finding]) -> [Finding] {
      let wholeRegex = Text.compile(wholePathPattern)
      let compiledRules = compiledRuleExclusions()
      return findings.filter { finding in
        if let wholeRegex, finding.file.contains(wholeRegex) {
          return false
        }
        return !Self.matchesRuleExclusion(finding: finding, compiledRules: compiledRules)
      }
    }

    func filterRenderedLines(_ lines: [String], context: PathContext) -> [String] {
      let afterWhole = Text.filterExclude(lines, wholePathPattern)
      guard !ruleExclusions.isEmpty else {
        return afterWhole
      }
      let compiledRules = compiledRuleExclusions()
      guard !compiledRules.isEmpty else {
        return afterWhole
      }
      return afterWhole.filter { line in
        guard let finding = Swiftcheck.parseFindingLine(line, context: context) else {
          return true
        }
        return !Self.matchesRuleExclusion(finding: finding, compiledRules: compiledRules)
      }
    }

    private func compiledRuleExclusions() -> [(ruleId: String, regex: Regex<AnyRegexOutput>)] {
      ruleExclusions.compactMap { entry in
        Text.compile(entry.pattern).map { (entry.ruleId, $0) }
      }
    }

    private static func matchesRuleExclusion(
      finding: Finding,
      compiledRules: [(ruleId: String, regex: Regex<AnyRegexOutput>)]
    ) -> Bool {
      compiledRules.contains { entry in
        entry.ruleId == finding.ruleId && finding.file.contains(entry.regex)
      }
    }

    private static func isValidRuleIdentifier(_ value: String) -> Bool {
      guard let first = value.unicodeScalars.first, first >= "a", first <= "z" else {
        return false
      }
      return value.unicodeScalars.allSatisfy { scalar in
        (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") || scalar == "_"
      }
    }
  }
}
