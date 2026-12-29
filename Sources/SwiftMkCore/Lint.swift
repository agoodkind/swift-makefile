//
//  Lint.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-25.
//  Copyright © 2026, all rights reserved.
//

import Foundation

#if canImport(Darwin)
  import Darwin
#endif

// MARK: - Lint

public enum Lint {
  static let remediation = "Fix the new findings before this gate will pass."

  static let complexityRulesDefault = [
    "cyclomatic_complexity", "function_body_length", "closure_body_length", "file_length",
    "type_body_length", "function_parameter_count", "large_tuple", "nesting", "todo",
  ].joined(separator: ",")

  static func complexityRules() -> [String] {
    Env.get("COMPLEXITY_RULES", complexityRulesDefault).split(separator: ",").map(String.init)
  }

  // MARK: concurrency

  private static let loadAverageSampleCount = 3
  private static let currentLoadIndex = 0
  private static let reservedProcessorCount = 1
  private static let singleProcessorMinimum = 1
  private static let multiProcessorMinimum = 2
  private static let multiProcessorThreshold = 2

  static func effectiveConcurrency() -> Int {
    let requested = Env.get("LINT_CONCURRENCY", "auto")
    let processors = max(ProcessInfo.processInfo.activeProcessorCount, 1)
    if requested != "auto" { return Int(requested) ?? 0 }
    var loads = [Double](repeating: 0, count: loadAverageSampleCount)
    #if canImport(Darwin)
      getloadavg(&loads, Int32(loadAverageSampleCount))
    #endif
    var value = Int(
      Double(processors) - loads[currentLoadIndex] - Double(reservedProcessorCount))
    let minimum =
      processors < multiProcessorThreshold
      ? singleProcessorMinimum : multiProcessorMinimum
    if value < minimum { value = minimum }
    if value > processors { value = processors }
    return value
  }

  static func lintEnvironment() -> [String: String] {
    let concurrency = effectiveConcurrency()
    return concurrency > 0 ? ["SWIFTLINT_NUMBER_OF_THREADS": String(concurrency)] : [:]
  }

  // MARK: line ranges

  private static let rangeFieldFile = 0
  private static let rangeFieldStart = 1
  private static let rangeFieldEnd = 2
  private static let rangeMinimumFieldCount = 3

  static func parseRangesFile(_ path: String) -> [LineRange] {
    Text.readLines(path).compactMap { line in
      let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(
        String.init)
      guard parts.count >= rangeMinimumFieldCount,
        let start = Int(parts[rangeFieldStart]), let end = Int(parts[rangeFieldEnd])
      else {
        return nil
      }
      return LineRange(file: parts[rangeFieldFile], start: start, end: end)
    }
  }

  private static func fileSize(_ path: String) -> Int {
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      return (attributes[.size] as? Int) ?? 0
    } catch {
      return 0
    }
  }

  static func applyLineRanges(_ findingsPath: String) {
    let rangesPath = Env.get("LINT_LINE_RANGES")
    guard !rangesPath.isEmpty, FileManager.default.fileExists(atPath: rangesPath),
      fileSize(rangesPath) > 0
    else { return }
    let ranges = parseRangesFile(rangesPath)
    let filtered = Capture.filterByRanges(Text.readLines(findingsPath), ranges: ranges)
    do {
      try Text.writeLines(filtered, to: findingsPath)
    } catch {
      Output.error("lint: could not write filtered findings to \(findingsPath): \(error)")
    }
  }

  // MARK: swiftlint

  static func swiftlintExclude() -> String {
    Text.excludePattern(
      Env.get("SWIFTLINT_DEFAULT_EXCLUDE_PATHS"), Env.get("SWIFTLINT_EXCLUDE_PATHS"))
  }

  /// Returns false when SwiftLint could not check the files.
  static func captureSwiftlint(
    rawPath: String, findingsPath: String, onlyRules: [String], context: PathContext
  ) -> Bool {
    Output.debug("swiftlint: capturing findings (only: \(onlyRules.joined(separator: ",")))")
    guard LintResources.ensure(context: context) else {
      Output.log("swiftlint: FAILED")
      Output.log("  swift-mk could not write the SwiftLint configuration.")
      Capture.write(
        "swiftlint: swift-mk could not write the SwiftLint configuration.\n", to: rawPath)
      Capture.write("", to: findingsPath)
      GateStatus.last = 1
      return false
    }
    guard let files = LintFileList.selected(context: context) else {
      return false
    }
    let flags = Env.words(
      Env.get("SWIFTLINT_FLAGS", "--config .make/swiftlint.yml --reporter xcode"))
    let results = SwiftlintCapture.run(
      SwiftlintCapture.invocations(onlyRules: onlyRules, flags: flags, files: files),
      rawPath: rawPath)
    Capture.extractFindings(
      rawPath: rawPath,
      findingsPath: findingsPath,
      excludePattern: swiftlintExclude(),
      context: context
    )
    applyLineRanges(findingsPath)
    guard let pattern = Text.compile(Capture.findingPattern) else {
      return false
    }
    return results.allSatisfy { result in
      result.status == 0
        || result.combined.components(separatedBy: "\n").contains { $0.contains(pattern) }
    }
  }

  static func captureSwiftlintStructured(
    rawPath: String,
    onlyRules: [String],
    context: PathContext
  ) -> [Finding] {
    SwiftlintCapture.capture(rawPath: rawPath, onlyRules: onlyRules, context: context)
  }

  @discardableResult
  public static func runSwiftlint(context: PathContext) -> Bool {
    checkSwiftlint(context: context, scan: SwiftlintScan(context: context))
  }

  static func checkSwiftlint(context: PathContext, scan: SwiftlintScan) -> Bool {
    Capture.ensureMakeDir()
    guard LintResources.ensure(context: context) else {
      Output.log("swiftlint: FAILED")
      Output.log("  swift-mk could not write the SwiftLint configuration.")
      GateStatus.last = 1
      Baseline.recordFailedGate("swiftlint")
      return false
    }
    Output.debug("swiftlint: running gate")
    return StructuredGate.run(
      gateName: "swiftlint",
      findings: scan.style,
      baselinePath: Env.get("SWIFTLINT_BASELINE", ".swiftlint-baseline.jsonl"),
      remediation: remediation
    )
  }

  // MARK: complexity

  @discardableResult
  public static func runComplexity(context: PathContext) -> Bool {
    checkComplexity(context: context, scan: SwiftlintScan(context: context))
  }

  static func checkComplexity(context: PathContext, scan: SwiftlintScan) -> Bool {
    Capture.ensureMakeDir()
    Output.debug("lint-complexity: running gate")
    guard LintResources.ensure(context: context) else {
      Output.log("lint-complexity: FAILED")
      Output.log("  swift-mk could not write the SwiftLint configuration.")
      GateStatus.last = 1
      Baseline.recordFailedGate("lint-complexity")
      return false
    }
    return StructuredGate.run(
      gateName: "lint-complexity",
      findings: scan.complexity,
      baselinePath: Env.get(
        "SWIFTLINT_COMPLEXITY_BASELINE", ".swiftlint-complexity-baseline.jsonl"),
      remediation: remediation
    )
  }

  // MARK: deadcode (periphery)

  // periphery exits with status 0 when it does not find unused declarations.
  // Status 1 reports unused declarations. Status 2 or higher reports a build or usage failure.
  static let deadcodeHardFailStatus: Int32 = 2

  static func peripheryExclude() -> String {
    Text.excludePattern(
      Env.get("PERIPHERY_DEFAULT_EXCLUDE_PATHS"), Env.get("PERIPHERY_EXCLUDE_PATHS"))
  }

  /// The returned Xcode index path supports the coverage-completeness check.
  @discardableResult
  public static func captureDeadcode(
    rawPath: String,
    findingsPath: String,
    context: PathContext
  ) -> String? {
    Output.debug("periphery: capturing dead-code findings")
    guard let periphery = Periphery.preparedBin() else {
      let message = "periphery: pinned executable unavailable"
      Output.error(message)
      GateStatus.last = deadcodeHardFailStatus
      Capture.write(DeadcodeScan.packageScanLabel + "\n" + message + "\n", to: rawPath)
      Capture.write("", to: findingsPath)
      return nil
    }
    if FileManager.default.fileExists(atPath: "Package.swift")
      || !DeadcodeScan.xcodeScanEnabled(Env.get("SWIFT_MK_XCODE_BUILD"))
    {
      Output.log(DeadcodeScan.packageScanLabel)
      let args = peripheryPackageScanArguments()
      // periphery builds the package and must share BuildLock with other builds.
      let result = BuildLock.withLock {
        Shell.runForwardingAndCapturing(
          periphery, args, environment: lintEnvironment())
      }
      GateStatus.last = result.status
      Capture.write(DeadcodeScan.packageScanLabel + "\n" + result.combined, to: rawPath)
    } else {
      GateStatus.last = 0
      Capture.write("", to: rawPath)
    }
    let indexStore = DeadcodeScan.appendXcodeFindings(rawPath: rawPath)
    Capture.extractFindings(
      rawPath: rawPath,
      findingsPath: findingsPath,
      excludePattern: peripheryExclude(),
      context: context
    )
    applyLineRanges(findingsPath)
    return indexStore
  }

  // Periphery and product builds must use compatible module-cache settings.
  // Include compile-cache flags even when PERIPHERY_ARGS overrides scan options.
  static func peripheryPackageScanArguments() -> [String] {
    var args = Env.words(
      Env.get("PERIPHERY_ARGS", "scan --config .make/periphery.yml --strict"))
    // Periphery joins these arguments into a Bash command before it runs SwiftPM.
    var compileFlags = SwiftPM.compileCacheArguments(buildSystem: "native").map { argument in
      if argument.contains(where: \.isWhitespace) || argument.contains("'") {
        return Build.shellQuoted(argument)
      }
      return argument
    }
    guard !compileFlags.isEmpty else {
      return args
    }
    // Periphery builds the package during its scan. Use the native backend because the
    // default Swift Build backend reports a missing SDK stat cache for cached builds.
    compileFlags.append(contentsOf: ["--build-system", "native"])
    if let passthroughIndex = args.firstIndex(of: "--") {
      args.insert(contentsOf: compileFlags, at: args.index(after: passthroughIndex))
    } else {
      args.append("--")
      args.append(contentsOf: compileFlags)
    }
    return args
  }

  // periphery prints findings with warning:. Its summary does not include file:line:col.
  static func isSwiftCompileError(_ line: String) -> Bool {
    line.range(of: #"\.swift:[0-9]+:[0-9]+: error:"#, options: .regularExpression) != nil
  }

  static func parseDeadcodeFindings(findingsPath: String, context: PathContext) -> [Finding] {
    Text.readLines(findingsPath)
      .compactMap(parsePeripheryFinding)
      .map { normalizeFinding($0, context: context) }
      .filter { !LintFileList.isTest($0.file) }
  }

  @discardableResult
  public static func runDeadcode(context: PathContext) -> Bool {
    Capture.ensureMakeDir()
    Output.debug("lint-deadcode: running gate")
    let raw = ".make/periphery.raw.out"
    let findings = ".make/periphery.out"
    let indexStore = captureDeadcode(rawPath: raw, findingsPath: findings, context: context)
    let status = GateStatus.last
    // A failed build can produce an incomplete index and false unused-code findings.
    // Reject build failures before comparing findings with the baseline.
    if reportDeadcodeBuildFailure(rawPath: raw, status: status) {
      Baseline.recordFailedGate("lint-deadcode")
      return false
    }
    // Package scans do not cover sources included only in Xcode targets.
    if case .incomplete(let message) = DeadcodeCoverageCompleteness.assert(
      xcodeIndexStorePath: indexStore, context: context)
    {
      Output.log("lint-deadcode: FAILED")
      Output.log(message)
      Baseline.recordFailedGate("lint-deadcode")
      return false
    }
    let parsedFindings = LintFileList.dropGenerated(
      parseDeadcodeFindings(findingsPath: findings, context: context))
    return StructuredGate.run(
      gateName: "lint-deadcode",
      findings: parsedFindings,
      baselinePath: Env.get("PERIPHERY_BASELINE", ".periphery-baseline.jsonl"),
      remediation: remediation
    )
  }
}

private func parsePeripheryFinding(_ line: String) -> Finding? {
  let fileCaptureGroup = 1
  let lineCaptureGroup = 2
  let columnCaptureGroup = 3
  let messageCaptureGroup = 4
  let pattern = #"^(.*?):([0-9]+):([0-9]+): (?:warning|error): (.*)$"#
  let expression: NSRegularExpression
  do {
    expression = try NSRegularExpression(pattern: pattern)
  } catch {
    return nil
  }
  guard
    let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
  else {
    return nil
  }
  guard let fileRange = Range(match.range(at: fileCaptureGroup), in: line),
    let lineRange = Range(match.range(at: lineCaptureGroup), in: line),
    let columnRange = Range(match.range(at: columnCaptureGroup), in: line),
    let messageRange = Range(match.range(at: messageCaptureGroup), in: line),
    let lineNumber = Int(line[lineRange]),
    let columnNumber = Int(line[columnRange])
  else {
    return nil
  }
  let message = String(line[messageRange])
  return Finding(
    tool: "periphery",
    ruleId: "",
    file: String(line[fileRange]),
    line: lineNumber,
    column: columnNumber,
    severity: .warning,
    message: message,
    usr: nil,
    symbol: firstSingleQuotedToken(in: message)
  )
}

private func firstSingleQuotedToken(in text: String) -> String {
  guard let openIndex = text.firstIndex(of: "'") else {
    return ""
  }
  let tokenStart = text.index(after: openIndex)
  guard let closeIndex = text[tokenStart...].firstIndex(of: "'") else {
    return ""
  }
  return String(text[tokenStart..<closeIndex])
}

private func normalizeFinding(_ finding: Finding, context: PathContext) -> Finding {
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

// MARK: - GateStatus

enum GateStatus {
  nonisolated(unsafe) static var last: Int32 = 0
}
