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
  /// Only the shared configuration enables every default complexity rule in the full scan.
  final class Batch {
    var complexity: [Finding]?

    func record(_ findings: [Finding], status: Int32) {
      complexity = nil
      let config = Env.get("SWIFT_MK_SWIFTLINT_CONFIG", ".make/swiftlint.yml")
      guard status == 0 || !findings.isEmpty,
        !findings.contains(where: \.file.isEmpty),
        Env.get("SWIFTLINT", "swiftlint") == "swiftlint",
        SwiftlintCapture.structuredFlags() == ["--config", config],
        Lint.complexityRules().joined(separator: ",") == Lint.complexityRulesDefault
      else { return }
      let rules = Set(Lint.complexityRules())
      complexity = findings.filter { rules.contains($0.ruleId) }
    }
  }

  struct Invocation {
    let executable: String
    let arguments: [String]
    let environment: [String: String]
  }

  static func invocation(onlyRules: [String], flags: [String]) -> Invocation {
    let onlyArgs = onlyRules.flatMap { ["--only-rule", $0] }
    let swiftlint = Env.get("SWIFTLINT", "swiftlint")
    let lintFiles = Env.get("LINT_FILES")
    if !lintFiles.isEmpty {
      let files = Env.words(lintFiles)
      var environment = Lint.lintEnvironment()
      for (index, file) in files.enumerated() {
        environment["SCRIPT_INPUT_FILE_\(index)"] = file
      }
      environment["SCRIPT_INPUT_FILE_COUNT"] = String(files.count)
      return Invocation(
        executable: swiftlint,
        arguments: ["lint", "--strict", "--use-script-input-files"] + onlyArgs + flags,
        environment: environment
      )
    }

    // Keep excluded or git-ignored explicit targets out of swiftlint itself.
    let targets = Lint.dropGitIgnored(
      Text.filterExclude(
        Env.words(Env.get("SWIFTLINT_TARGETS", "Sources Tests Package.swift")),
        Lint.swiftlintExclude()
      )
    )
    return Invocation(
      executable: swiftlint,
      arguments: ["lint", "--strict"] + onlyArgs + flags + targets,
      environment: Lint.lintEnvironment()
    )
  }

  static func capture(rawPath: String, onlyRules: [String], context: PathContext) -> [Finding] {
    Output.debug(
      "swiftlint: capturing structured findings (only: \(onlyRules.joined(separator: ",")))")
    guard LintResources.ensure(context: context) else {
      // A setup failure must fail the gate even when no source findings exist.
      let message = "swiftlint: swift-mk could not write the SwiftLint configuration."
      Output.error(message)
      GateStatus.last = 1
      Capture.write(message + "\n", to: rawPath)
      return [configUnavailableFinding(message)]
    }
    Capture.write("", to: rawPath)
    let invocation = invocation(onlyRules: onlyRules, flags: structuredFlags())
    let result = Shell.run(
      invocation.executable,
      invocation.arguments + ["--reporter", "json"],
      environment: invocation.environment
    )
    GateStatus.last = result.status
    Capture.write(result.combined, to: rawPath)
    var captured: [Finding] = []
    var decodeError: Error?
    do {
      captured = try FindingsSource.decodeSwiftlintJSON(result.stdout)
    } catch {
      decodeError = error
      Output.error(
        "swiftlint: \(error); failing the gate rather than passing on undecodable output")
    }

    let normalized = captured.map { normalize($0, context: context) }
    let excluded = applyExclude(normalized)
    let notIgnored = dropGitIgnored(excluded)
    var findings = applyLineRanges(notIgnored)
    if let decodeError {
      // Append decoding failures after filters to prevent source exclusions from
      // suppressing a failure to read the linter output.
      findings.append(undecodableFinding(decodeError))
    }
    return findings
  }

  private static func configUnavailableFinding(_ message: String) -> Finding {
    Finding(
      tool: "swiftlint",
      ruleId: "config-unavailable",
      file: "",
      line: 0,
      column: 0,
      severity: .error,
      message: message
    )
  }

  private static func undecodableFinding(_ error: Error) -> Finding {
    Finding(
      tool: "swiftlint",
      ruleId: "output-not-decodable",
      file: "",
      line: 0,
      column: 0,
      severity: .error,
      message:
        "swiftlint --reporter json output could not be decoded; "
        + "the gate cannot verify results: \(error)"
    )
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

  private static func applyExclude(_ findings: [Finding]) -> [Finding] {
    let includedFiles = Set(Text.filterExclude(findings.map(\.file), Lint.swiftlintExclude()))
    return findings.filter { includedFiles.contains($0.file) }
  }

  private static func dropGitIgnored(_ findings: [Finding]) -> [Finding] {
    let files = Set(findings.map(\.file).filter { !$0.isEmpty })
    let keptFiles = Set(Lint.dropGitIgnored(Array(files)))
    return findings.filter { $0.file.isEmpty || keptFiles.contains($0.file) }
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
