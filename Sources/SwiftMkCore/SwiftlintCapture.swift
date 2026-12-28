//
//  SwiftlintCapture.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-09-02.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - SwiftlintCapture

enum SwiftlintCapture {
  struct Invocation {
    let executable: String
    let arguments: [String]
    let environment: [String: String]
  }

  /// The rules that apply to test files. `custom_rules` bans inline disabling.
  static let testRules = [
    "balanced_xctest_lifecycle", "custom_rules", "empty_xctest_method", "file_header",
    "final_test_case", "nimble_operator", "prefer_nimble", "private_unit_test",
    "quick_discouraged_call", "quick_discouraged_focused_test",
    "quick_discouraged_pending_test", "single_test_class", "test_case_accessibility",
    "xct_specific_matcher", "xctfail_message",
  ]

  /// Returns one SwiftLint run for app files and one for test files. It omits a run
  /// that does not have files or rules.
  static func invocations(
    onlyRules: [String], flags: [String], files: LintFileList
  ) -> [Invocation] {
    var runs: [Invocation] = []
    if let run = invocation(rules: onlyRules, flags: flags, files: files.app) {
      runs.append(run)
    }
    // SwiftLint enables a disabled rule when --only-rule lists it explicitly.
    let onActions = Build.isGitHubActionsCI(
      githubActions: Env.get("GITHUB_ACTIONS"), githubRunId: Env.get("GITHUB_RUN_ID"))
    let rules = testRules.filter { rule in
      (!onActions || rule != "file_header") && (onlyRules.isEmpty || onlyRules.contains(rule))
    }
    if !rules.isEmpty, let run = invocation(rules: rules, flags: flags, files: files.tests) {
      runs.append(run)
    }
    return runs
  }

  private static func invocation(
    rules: [String], flags: [String], files: [String]
  ) -> Invocation? {
    let targets = Text.filterExclude(files, Lint.swiftlintExclude())
    guard !targets.isEmpty else {
      return nil
    }
    var environment = Lint.lintEnvironment()
    for (index, file) in targets.enumerated() {
      environment["SCRIPT_INPUT_FILE_\(index)"] = file
    }
    environment["SCRIPT_INPUT_FILE_COUNT"] = String(targets.count)
    return Invocation(
      executable: Env.get("SWIFTLINT", "swiftlint"),
      arguments: ["lint", "--strict", "--use-script-input-files"]
        + rules.flatMap { ["--only-rule", $0] } + flags,
      environment: environment)
  }

  /// Runs each invocation and writes the combined output to `rawPath`.
  static func run(
    _ invocations: [Invocation], rawPath: String, extraArguments: [String] = []
  ) -> [Shell.Result] {
    Output.debug("swiftlint: starting \(invocations.count) run(s)")
    let results = invocations.map { invocation in
      Shell.run(
        invocation.executable,
        invocation.arguments + extraArguments,
        environment: invocation.environment)
    }
    GateStatus.last = results.map(\.status).first { $0 != 0 } ?? 0
    Capture.write(results.map(\.combined).joined(), to: rawPath)
    return results
  }

  static func capture(rawPath: String, onlyRules: [String], context: PathContext) -> [Finding] {
    Output.debug(
      "swiftlint: capturing structured findings (only: \(onlyRules.joined(separator: ",")))")
    guard LintResources.ensure(context: context) else {
      return setupFailure(
        "swiftlint: swift-mk could not write the SwiftLint configuration.", rawPath: rawPath)
    }
    guard let files = LintFileList.selected(context: context) else {
      return setupFailure("swiftlint: swift-mk could not select the files.", rawPath: rawPath)
    }
    let results = run(
      invocations(onlyRules: onlyRules, flags: structuredFlags(), files: files),
      rawPath: rawPath,
      extraArguments: ["--reporter", "json"])
    var captured: [Finding] = []
    var failures: [Finding] = []
    for result in results {
      do {
        let decoded = try FindingsSource.decodeSwiftlintJSON(result.stdout)
        captured += decoded
        // One run can fail while the other run reports findings.
        if result.status != 0, decoded.isEmpty {
          failures.append(runFailure(result))
        }
      } catch {
        let message = "swiftlint: exit status \(result.status): \(error)\n\(result.combined)"
        Output.error(message)
        failures.append(toolFailure(ruleId: "output-not-decodable", message: message))
      }
    }
    // Append failures after the line filter, which keeps only findings in changed lines.
    return applyLineRanges(captured.map { normalize($0, context: context) }) + failures
  }

  /// A failure of SwiftLint itself does not have a source file.
  static func isToolFailure(_ finding: Finding) -> Bool {
    finding.file.isEmpty
  }

  private static func toolFailure(ruleId: String, message: String) -> Finding {
    Finding(
      tool: "swiftlint",
      ruleId: ruleId,
      file: "",
      line: 0,
      column: 0,
      severity: .error,
      message: message
    )
  }

  private static func runFailure(_ result: Shell.Result) -> Finding {
    let output = result.combined.trimmingCharacters(in: .whitespacesAndNewlines)
    return toolFailure(
      ruleId: "run-failed",
      message: "swiftlint: exit status \(result.status) without findings. "
        + output)
  }

  private static func setupFailure(_ message: String, rawPath: String) -> [Finding] {
    Output.error(message)
    GateStatus.last = 1
    Capture.write(message + "\n", to: rawPath)
    return [toolFailure(ruleId: "config-unavailable", message: message)]
  }

  private static func structuredFlags() -> [String] {
    let flags = Env.words(Env.get("SWIFTLINT_FLAGS", "--config .make/swiftlint.yml"))
    var filtered: [String] = []
    var shouldSkipNext = false
    for flag in flags {
      if shouldSkipNext {
        shouldSkipNext = false
        continue
      }
      if flag == "--reporter" {
        shouldSkipNext = true
        continue
      }
      if flag.hasPrefix("--reporter=") {
        continue
      }
      filtered.append(flag)
    }
    return filtered
  }

  private static func normalize(_ finding: Finding, context: PathContext) -> Finding {
    Finding(
      tool: finding.tool,
      ruleId: finding.ruleId,
      file: Findings.normalizePath(finding.file, context),
      line: finding.line,
      column: finding.column,
      severity: finding.severity,
      message: finding.message,
      usr: finding.usr,
      symbol: finding.symbol,
      hints: finding.hints
    )
  }

  private static func applyLineRanges(_ findings: [Finding]) -> [Finding] {
    let rangesPath = Env.get("LINT_LINE_RANGES")
    guard !rangesPath.isEmpty, FileManager.default.fileExists(atPath: rangesPath),
      !Text.readLines(rangesPath).isEmpty
    else { return findings }
    let ranges = Lint.parseRangesFile(rangesPath)
    return findings.filter { finding in
      ranges.contains { $0.contains(file: finding.file, line: finding.line) }
    }
  }
}

// MARK: - SwiftlintScan

/// One SwiftLint scan that the `lint-swiftlint` and `lint-complexity` checks share.
/// Both checks report a failure of SwiftLint itself.
final class SwiftlintScan {
  private let context: PathContext
  private let rawPath: String
  private lazy var findings = SwiftlintCapture.capture(
    rawPath: rawPath, onlyRules: [], context: context)

  var style: [Finding] {
    let rules = Set(Lint.complexityRules())
    return findings.filter { !rules.contains($0.ruleId) }
  }

  var complexity: [Finding] {
    let rules = Set(Lint.complexityRules())
    return findings.filter { finding in
      SwiftlintCapture.isToolFailure(finding) || rules.contains(finding.ruleId)
    }
  }

  init(context: PathContext, rawPath: String = ".make/swiftlint.raw.out") {
    self.context = context
    self.rawPath = rawPath
  }
}
