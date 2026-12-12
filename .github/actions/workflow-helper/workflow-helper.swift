#!/usr/bin/env swift
import CryptoKit
import Darwin
import Foundation

// Keep the reusable workflow's non-trivial argument plumbing in one typed
// helper action. Swift handles JSON decoding, optional signing arguments, and
// argv construction with explicit types, while the composite action handles
// distribution to consumer repositories.

private enum WorkflowMode: String {
  case resolveExtraTargets = "resolve-extra-targets"
  case runMakeWithTeam = "run-make-with-team"
  case runMakeWithSigning = "run-make-with-signing"
  case runExtraTargets = "run-extra-targets"
  case runReleaseBuild = "run-release-build"
  case validateSigningInputs = "validate-signing-inputs"
  case validateGate = "validate-gate"
  case resolveReleaseArtifacts = "resolve-release-artifacts"
  case notarizeReleaseArtifacts = "notarize-release-artifacts"
  case refreshVerifyChecksums = "refresh-verify-checksums"
  case publishCheck = "publish-check"
  case publishOutstandingChecks = "publish-outstanding-checks"
}

private enum WorkflowHelperError: LocalizedError {
  case missingMode
  case unknownMode(String)
  case invalidArguments(String)
  case missingEnvironmentValue(String)
  case unsupportedGate(String)
  case invalidJSON(label: String, underlying: Error)
  case invalidJSONShape(label: String)
  case invalidJSONElement(label: String)
  case failedCommand(command: String, exitStatus: Int32)
  case missingSigningCertificate
  case missingSigningSecret(String)
  case missingExecutable(String)
  case noArtifactsMatched
  case directoryChangeFailed(String)
  case globFailed(pattern: String, status: Int32)
  case malformedChecksumLine(String)
  case emptyChecksumFile
  case checksumMismatch(distDir: String)

  var errorDescription: String? {
    switch self {
    case .missingMode:
      return "workflow-helper: expected a subcommand"
    case let .unknownMode(mode):
      return "workflow-helper: unknown subcommand \(mode)"
    case let .invalidArguments(usage):
      return "workflow-helper: usage: \(usage)"
    case let .missingEnvironmentValue(key):
      return "workflow-helper: \(key) is empty"
    case let .unsupportedGate(gate):
      return
        "ci-gate: unsupported gate '\(gate)'. Supported gates: verify, extra-targets, "
        + "release-build, verify-build, verify-test, verify-quality, build, test, lint, "
        + "audit, build-check, quality-guard, lint-swiftlint, lint-format, "
        + "lint-complexity, lint-deadcode, swiftcheck-extra"
    case let .invalidJSON(label, underlying):
      return "\(label) must be a JSON array of strings: \(underlying.localizedDescription)"
    case let .invalidJSONShape(label):
      return "\(label) must be a JSON array of strings"
    case let .invalidJSONElement(label):
      return "\(label) must contain only strings"
    case let .failedCommand(command, exitStatus):
      return "\(command) exited with status \(exitStatus)"
    case .missingSigningCertificate:
      return
        "workflow-helper: signed CI needs a certificate, and neither "
        + "APPLE_DEVELOPER_ID_P12_BASE64 nor APPLE_DISTRIBUTION_P12_BASE64 is set. "
        + "Set the one this repository signs CI with: Apple Distribution when the "
        + "runner is not a registered device, Developer ID otherwise. "
        + "If this fails in a Dependabot run, check that the same secret name is "
        + "available as a Dependabot secret"
    case let .missingSigningSecret(name):
      return
        "workflow-helper: \(name) is required for signed CI; "
        + "if this fails in a Dependabot run, check that the same secret name "
        + "is available as a Dependabot secret"
    case let .missingExecutable(path):
      return "notarize: SWIFT_MK_BIN is not executable at '\(path)'"
    case .noArtifactsMatched:
      return "notarize: no artifacts matched the notarize pattern"
    case let .directoryChangeFailed(path):
      return "workflow-helper: could not change directory to '\(path)'"
    case let .globFailed(pattern, status):
      return "resolve-release-artifacts: glob failed for '\(pattern)' with status \(status)"
    case let .malformedChecksumLine(line):
      return "release-checksums: checksums.txt has a malformed line: \(line)"
    case .emptyChecksumFile:
      return "release-checksums: checksums.txt does not list any assets"
    case let .checksumMismatch(distDir):
      return "release-checksums: checksums.txt does not match the assets in \(distDir)"
    }
  }
}

private struct Environment {
  private let values: [String: String]

  init(values: [String: String] = ProcessInfo.processInfo.environment) {
    self.values = values
  }

  func optional(_ key: String) -> String {
    values[key] ?? ""
  }

  func bool(_ key: String) -> Bool {
    ["1", "true", "yes"].contains(optional(key).lowercased())
  }

  func required(_ key: String) throws -> String {
    let value = optional(key)
    if value.isEmpty {
      throw WorkflowHelperError.missingEnvironmentValue(key)
    }
    return value
  }
}

private func splitWords(_ rawValue: String) -> [String] {
  rawValue.split(whereSeparator: \.isWhitespace).map(String.init)
}

private func runCommand(
  executable: String,
  arguments: [String],
  environmentOverrides: [String: String] = [:],
  unsetEnvironmentKeys: [String] = []
) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = [executable] + arguments
  var childEnvironment = ProcessInfo.processInfo.environment
  for key in unsetEnvironmentKeys {
    childEnvironment.removeValue(forKey: key)
  }
  process.environment = childEnvironment.merging(environmentOverrides) { _, newValue in
    newValue
  }
  process.standardInput = FileHandle.standardInput
  process.standardOutput = FileHandle.standardOutput
  process.standardError = FileHandle.standardError

  try process.run()
  process.waitUntilExit()

  if process.terminationStatus != 0 {
    let renderedCommand = ([executable] + arguments).joined(separator: " ")
    throw WorkflowHelperError.failedCommand(
      command: renderedCommand,
      exitStatus: process.terminationStatus
    )
  }
}

private func makeArguments(
  target: String,
  makeArgs: String,
  signingArguments: [String]
) -> [String] {
  var commandArguments = [target]
  commandArguments.append(contentsOf: splitWords(makeArgs))
  commandArguments.append(contentsOf: signingArguments)
  return commandArguments
}

private func makeSigningArguments(
  certSHA1: String,
  codeSignKeychain: String,
  teamID: String
) -> [String] {
  var arguments: [String] = []
  if !certSHA1.isEmpty {
    arguments.append("CODE_SIGN_IDENTITY=\(certSHA1)")
  }
  if !codeSignKeychain.isEmpty {
    arguments.append("CODE_SIGN_KEYCHAIN=\(codeSignKeychain)")
  }
  if !teamID.isEmpty {
    arguments.append("DEVELOPMENT_TEAM=\(teamID)")
  }
  return arguments
}

private func requireSigningSecret(_ present: Bool, name: String) throws {
  guard present else {
    throw WorkflowHelperError.missingSigningSecret(name)
  }
}

private func validateSigningInputs(environment: Environment) throws {
  if environment.bool("IMPORT_SIGNING_CERT") {
    try requireSigningCertificate(environment: environment)
  }

  if environment.bool("INSTALL_PROVISIONING_PROFILE") {
    try requireSigningSecret(
      environment.bool("HAS_PROVISIONING_PROFILE"),
      name: "APPLE_DEVELOPER_ID_PROFILE_BASE64"
    )
  }
}

/// A signed build needs at least one certificate, and each certificate it does
/// supply needs its password.
///
/// Which certificate is right depends on where the build runs. A machine that is
/// not a registered device cannot use development provisioning, so it signs with
/// Apple Distribution and App Store profiles; a build producing something a person
/// downloads signs with Developer ID. A repository that does both supplies both,
/// and `signing-identity-name` decides which one a given build uses. So this
/// refuses only the case where neither was supplied, rather than naming one.
private func requireSigningCertificate(environment: Environment) throws {
  let hasDeveloperID = environment.bool("HAS_DEVELOPER_ID_CERT")
  let hasDistribution = environment.bool("HAS_DISTRIBUTION_CERT")

  guard hasDeveloperID || hasDistribution else {
    throw WorkflowHelperError.missingSigningCertificate
  }
  if hasDeveloperID {
    try requireSigningSecret(
      environment.bool("HAS_DEVELOPER_ID_PASSWORD"),
      name: "APPLE_DEVELOPER_ID_P12_PASSWORD"
    )
  }
  if hasDistribution {
    try requireSigningSecret(
      environment.bool("HAS_DISTRIBUTION_PASSWORD"),
      name: "APPLE_DISTRIBUTION_P12_PASSWORD"
    )
  }
}

private func runMakeWithTeam(environment: Environment) throws {
  let makeTarget = try environment.required("MAKE_TARGET")
  let makeArgs = environment.optional("MAKE_ARGS")
  let teamID = environment.optional("TEAM_ID")

  var signingArguments: [String] = []
  if !teamID.isEmpty {
    signingArguments.append("DEVELOPMENT_TEAM=\(teamID)")
  }

  try runCommand(
    executable: "make",
    arguments: makeArguments(
      target: makeTarget,
      makeArgs: makeArgs,
      signingArguments: signingArguments
    )
  )
}

private func runMakeWithSigning(environment: Environment) throws {
  let makeTarget = try environment.required("MAKE_TARGET")
  let makeArgs = environment.optional("MAKE_ARGS")
  let certSHA1 = environment.optional("CERT_SHA1")
  let codeSignKeychain = environment.optional("CODE_SIGN_KEYCHAIN")
  let teamID = environment.optional("TEAM_ID")

  let signingArguments = makeSigningArguments(
    certSHA1: certSHA1,
    codeSignKeychain: codeSignKeychain,
    teamID: teamID)

  try runCommand(
    executable: "make",
    arguments: makeArguments(
      target: makeTarget,
      makeArgs: makeArgs,
      signingArguments: signingArguments
    )
  )
}

private func runExtraTargets(environment: Environment) throws {
  let rawExtraTargets = try environment.required("EXTRA_TARGETS_SHELL")
  let makeArgs = environment.optional("MAKE_ARGS")
  let certSHA1 = environment.optional("CERT_SHA1")
  let codeSignKeychain = environment.optional("CODE_SIGN_KEYCHAIN")
  let teamID = environment.optional("TEAM_ID")

  let signingArguments = makeSigningArguments(
    certSHA1: certSHA1,
    codeSignKeychain: codeSignKeychain,
    teamID: teamID)

  for target in splitWords(rawExtraTargets) {
    print("extra-targets: running \(target)")
    try runCommand(
      executable: "make",
      arguments: makeArguments(
        target: target,
        makeArgs: makeArgs,
        signingArguments: signingArguments
      )
    )
  }
}

private func runReleaseBuild(environment: Environment) throws {
  let rawBuildTarget = environment.optional("BUILD_TARGET")
  let buildTarget = rawBuildTarget.isEmpty ? "release-build" : rawBuildTarget
  let makeArgs = environment.optional("MAKE_ARGS")
  let certSHA1 = environment.optional("CERT_SHA1")
  let codeSignKeychain = environment.optional("CODE_SIGN_KEYCHAIN")
  let teamID = environment.optional("TEAM_ID")

  var signingArguments: [String] = []
  if !certSHA1.isEmpty {
    signingArguments.append("CODE_SIGN_IDENTITY=\(certSHA1)")
    signingArguments.append("DMG_SIGN_IDENTITY=\(certSHA1)")
  }
  if !codeSignKeychain.isEmpty {
    signingArguments.append("CODE_SIGN_KEYCHAIN=\(codeSignKeychain)")
  }
  if !teamID.isEmpty {
    signingArguments.append("DEVELOPMENT_TEAM=\(teamID)")
  }

  let optionalEnvironmentKeys = [
    "PROVISIONING_PROFILE_SPECIFIER",
    "RELEASE_TAG",
    "RELEASE_TRACK",
    "RELEASE_SOURCE_SHA",
    "ARTIFACT_VERSION",
    "MARKETING_VERSION",
    "CURRENT_PROJECT_VERSION",
    "APPLE_NOTARY_KEY_BASE64",
    "APPLE_NOTARY_KEY_ID",
    "APPLE_NOTARY_ISSUER_ID",
  ]
  var environmentOverrides: [String: String] = [:]
  var unsetKeys: [String] = []
  for key in optionalEnvironmentKeys {
    let value = environment.optional(key)
    if value.isEmpty {
      unsetKeys.append(key)
    } else {
      environmentOverrides[key] = value
    }
  }

  let rawDistDir = environment.optional("SWIFT_MK_DIST_DIR")
  environmentOverrides["SWIFT_MK_DIST_DIR"] = rawDistDir.isEmpty ? "dist" : rawDistDir

  try runCommand(
    executable: "make",
    arguments: makeArguments(
      target: buildTarget,
      makeArgs: makeArgs,
      signingArguments: signingArguments
    ),
    environmentOverrides: environmentOverrides,
    unsetEnvironmentKeys: unsetKeys
  )
}

private func parseTargets(rawJSON: String, label: String) throws -> [String] {
  let data = Data(rawJSON.utf8)

  let decodedValue: Any
  do {
    decodedValue = try JSONSerialization.jsonObject(with: data)
  } catch {
    throw WorkflowHelperError.invalidJSON(label: label, underlying: error)
  }

  guard let rawTargets = decodedValue as? [Any] else {
    throw WorkflowHelperError.invalidJSONShape(label: label)
  }

  var parsedTargets: [String] = []
  for rawTarget in rawTargets {
    guard let target = rawTarget as? String else {
      throw WorkflowHelperError.invalidJSONElement(label: label)
    }

    let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedTarget.isEmpty {
      continue
    }
    parsedTargets.append(trimmedTarget)
  }

  return parsedTargets
}

private func collectExtraTargets(
  explicitTargets: [String],
  legacyTargets: [String],
  builtInTargets: Set<String>
) -> [String] {
  var combinedTargets: [String] = []
  var seenTargets = Set<String>()

  for target in explicitTargets + legacyTargets {
    let normalizedTarget = target.lowercased()
    if builtInTargets.contains(normalizedTarget) {
      continue
    }
    if seenTargets.contains(target) {
      continue
    }

    combinedTargets.append(target)
    seenTargets.insert(target)
  }

  return combinedTargets
}

private func appendOutputText(_ text: String, outputPath: String) throws {
  guard let data = text.data(using: .utf8) else {
    return
  }

  let fileURL = URL(fileURLWithPath: outputPath)
  if FileManager.default.fileExists(atPath: outputPath) {
    let handle = try FileHandle(forWritingTo: fileURL)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
    return
  }

  try data.write(to: fileURL)
}

private func appendOutputLine(name: String, value: String, outputPath: String) throws {
  try appendOutputText("\(name)=\(value)\n", outputPath: outputPath)
}

private func validateGate(environment: Environment) throws {
  let gate = try environment.required("GATE")
  let outputPath = try environment.required("GITHUB_OUTPUT")

  let kind: String
  let installLintTools: String
  switch gate {
  case "verify":
    kind = "verify"
    installLintTools = "true"
  case "extra-targets":
    kind = "extra-targets"
    installLintTools = "false"
  case "release-build":
    kind = "release-build"
    installLintTools = "false"
  case "verify-build", "verify-test", "build", "test":
    kind = "make-target"
    installLintTools = "false"
  case "verify-quality", "lint", "audit", "build-check", "quality-guard",
    "lint-swiftlint", "lint-format", "lint-complexity", "lint-deadcode",
    "swiftcheck-extra":
    kind = "make-target"
    installLintTools = "true"
  default:
    throw WorkflowHelperError.unsupportedGate(gate)
  }

  try appendOutputLine(name: "kind", value: kind, outputPath: outputPath)
  try appendOutputLine(name: "install_lint_tools", value: installLintTools, outputPath: outputPath)
}

private func resolveReleaseArtifacts(environment: Environment) throws {
  let distDir = try environment.required("DIST_DIR")
  let notarizePattern = try environment.required("NOTARIZE_PATTERN")
  let outputPath = try environment.required("GITHUB_OUTPUT")

  let previousDirectory = FileManager.default.currentDirectoryPath
  guard FileManager.default.changeCurrentDirectoryPath(distDir) else {
    throw WorkflowHelperError.directoryChangeFailed(distDir)
  }
  defer {
    _ = FileManager.default.changeCurrentDirectoryPath(previousDirectory)
  }

  var matchedArtifacts: [String] = []
  for pattern in splitWords(notarizePattern) {
    var globResult = glob_t()
    let status = glob(pattern, 0, nil, &globResult)
    defer { globfree(&globResult) }

    if status == GLOB_NOMATCH {
      continue
    }
    if status != 0 {
      throw WorkflowHelperError.globFailed(pattern: pattern, status: status)
    }
    guard let pathv = globResult.gl_pathv else {
      continue
    }

    let matchCount = Int(globResult.gl_pathc)
    for index in 0..<matchCount {
      guard let cString = pathv[index] else {
        continue
      }
      let relativePath = String(cString: cString)
      if FileManager.default.fileExists(atPath: relativePath) {
        matchedArtifacts.append("\(distDir)/\(relativePath)")
      }
    }
  }

  var delimiter = "ARTIFACTS_EOF"
  while matchedArtifacts.contains(delimiter) {
    delimiter += "_EOF"
  }

  var lines = ["list<<\(delimiter)"]
  lines.append(contentsOf: matchedArtifacts)
  lines.append(delimiter)
  try appendOutputText(lines.joined(separator: "\n") + "\n", outputPath: outputPath)
}

private func notarizeReleaseArtifacts(environment: Environment) throws {
  let swiftMkBin = try environment.required("SWIFT_MK_BIN")
  guard FileManager.default.isExecutableFile(atPath: swiftMkBin) else {
    throw WorkflowHelperError.missingExecutable(swiftMkBin)
  }

  let rawArtifacts = environment.optional("ARTIFACT_PATH")
  let artifacts =
    rawArtifacts
    .split(whereSeparator: \.isNewline)
    .map { $0.trimmingCharacters(in: .whitespaces) }
    .filter { !$0.isEmpty }

  guard !artifacts.isEmpty else {
    throw WorkflowHelperError.noArtifactsMatched
  }

  try runCommand(executable: swiftMkBin, arguments: ["notarize"] + artifacts)
}

private func parseChecksumAssetName(from line: String) throws -> String {
  guard line.count > 66 else {
    throw WorkflowHelperError.malformedChecksumLine(line)
  }

  let digestEndIndex = line.index(line.startIndex, offsetBy: 64)
  let digest = line[..<digestEndIndex]
  guard digest.allSatisfy({ $0.isHexDigit }) else {
    throw WorkflowHelperError.malformedChecksumLine(line)
  }

  let firstSeparatorIndex = digestEndIndex
  let secondSeparatorIndex = line.index(after: firstSeparatorIndex)
  let assetStartIndex = line.index(after: secondSeparatorIndex)
  guard line[firstSeparatorIndex] == " ",
    line[secondSeparatorIndex] == " " || line[secondSeparatorIndex] == "*"
  else {
    throw WorkflowHelperError.malformedChecksumLine(line)
  }

  let assetName = String(line[assetStartIndex...])
  guard !assetName.isEmpty else {
    throw WorkflowHelperError.malformedChecksumLine(line)
  }
  return assetName
}

private func sha256Hex(atPath path: String) throws -> String {
  let fileURL = URL(fileURLWithPath: path)
  let handle = try FileHandle(forReadingFrom: fileURL)
  defer { try? handle.close() }

  var hasher = SHA256()
  while true {
    let chunk = try handle.read(upToCount: 65_536) ?? Data()
    if chunk.isEmpty {
      break
    }
    hasher.update(data: chunk)
  }

  let digest = hasher.finalize()
  return digest.map { String(format: "%02x", $0) }.joined()
}

private func computeChecksumsContent(assets: [String], distDir: String) throws -> String {
  var lines: [String] = []
  for asset in assets {
    let assetPath = (distDir as NSString).appendingPathComponent(asset)
    let digest = try sha256Hex(atPath: assetPath)
    lines.append("\(digest)  \(asset)")
  }
  return lines.joined(separator: "\n") + "\n"
}

private func refreshVerifyChecksums(environment: Environment) throws {
  let distDir = try environment.required("DIST_DIR")
  let checksumsPath = (distDir as NSString).appendingPathComponent("checksums.txt")

  guard FileManager.default.fileExists(atPath: checksumsPath) else {
    print("release-checksums: \(distDir) does not contain checksums.txt; refresh-verify skipped")
    return
  }

  let rawContent = try String(contentsOfFile: checksumsPath, encoding: .utf8)
  var assets: [String] = []
  for rawLine in rawContent.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
    let line = String(rawLine)
    if line.isEmpty {
      continue
    }
    assets.append(try parseChecksumAssetName(from: line))
  }

  guard !assets.isEmpty else {
    throw WorkflowHelperError.emptyChecksumFile
  }

  let refreshedContent = try computeChecksumsContent(assets: assets, distDir: distDir)
  try refreshedContent.write(toFile: checksumsPath, atomically: true, encoding: .utf8)
  print("release-checksums: refreshed checksums.txt for \(assets.joined(separator: " "))")

  let verifiedContent = try computeChecksumsContent(assets: assets, distDir: distDir)
  let diskContent = try String(contentsOfFile: checksumsPath, encoding: .utf8)
  guard verifiedContent == diskContent else {
    throw WorkflowHelperError.checksumMismatch(distDir: distDir)
  }
  print("release-checksums: checksums.txt matches \(assets.joined(separator: " "))")
}

private func publishCheckRun(
  name checkName: String,
  conclusion: String,
  headSHA: String,
  repository: String
) {
  if headSHA.isEmpty {
    fputs("publish-check: no head sha; did not publish \(checkName)=\(conclusion)\n", stderr)
    return
  }

  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = [
    "gh", "api", "repos/\(repository)/check-runs",
    "--method", "POST",
    "--field", "name=\(checkName)",
    "--field", "head_sha=\(headSHA)",
    "--field", "status=completed",
    "--field", "conclusion=\(conclusion)",
  ]
  let outputPipe = Pipe()
  process.standardOutput = outputPipe
  process.standardError = outputPipe

  do {
    try process.run()
    let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
      let outputText =
        String(data: outputData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        ?? ""
      fputs(
        "publish-check: could not publish \(checkName)=\(conclusion) (exit \(process.terminationStatus)): \(outputText)\n",
        stderr
      )
      return
    }
    print("publish-check: published \(checkName)=\(conclusion) on \(headSHA)")
  } catch {
    fputs(
      "publish-check: could not publish \(checkName)=\(conclusion): \(error.localizedDescription)\n",
      stderr
    )
  }
}

private func publishCheck(environment: Environment) throws {
  guard CommandLine.arguments.count == 4 else {
    throw WorkflowHelperError.invalidArguments("publish-check <checkName> <conclusion>")
  }
  let checkName = CommandLine.arguments[2]
  let conclusion = CommandLine.arguments[3]
  let headSHA = environment.optional("HEAD_SHA")
  let repository = environment.optional("GITHUB_REPOSITORY")
  publishCheckRun(name: checkName, conclusion: conclusion, headSHA: headSHA, repository: repository)
}

private func publishOutstandingChecks(environment: Environment) {
  let rawConclusion = environment.optional("UNFINISHED_CONCLUSION")
  var conclusion = rawConclusion.isEmpty ? "failure" : rawConclusion
  let headSHA = environment.optional("HEAD_SHA")
  let repository = environment.optional("GITHUB_REPOSITORY")

  let stages: [(String, String)] = [
    ("Build", environment.optional("BUILD_PUBLISHED")),
    ("Tests", environment.optional("TESTS_PUBLISHED")),
    ("Quality", environment.optional("QUALITY_PUBLISHED")),
    ("Release dry run", environment.optional("RELEASE_PUBLISHED")),
  ]

  for (checkName, publishedOutcome) in stages {
    if publishedOutcome == "success" {
      continue
    }
    publishCheckRun(
      name: checkName,
      conclusion: conclusion,
      headSHA: headSHA,
      repository: repository
    )
    conclusion = "cancelled"
  }
}

private func resolveExtraTargets(environment: Environment) throws {
  let explicitTargets = try parseTargets(
    rawJSON: environment.optional("EXTRA_TARGETS").isEmpty
      ? "[]" : environment.optional("EXTRA_TARGETS"),
    label: "EXTRA_TARGETS"
  )
  let legacyTargets = try parseTargets(
    rawJSON: environment.optional("LEGACY_TARGETS").isEmpty
      ? "[]" : environment.optional("LEGACY_TARGETS"),
    label: "LEGACY_TARGETS"
  )
  let builtInTargets = try parseTargets(
    rawJSON: environment.required("BUILTIN_TARGETS_JSON"),
    label: "BUILTIN_TARGETS_JSON"
  )
  let outputPath = try environment.required("GITHUB_OUTPUT")
  let combinedTargets = collectExtraTargets(
    explicitTargets: explicitTargets,
    legacyTargets: legacyTargets,
    builtInTargets: Set(builtInTargets.map { $0.lowercased() })
  )
  let targetsJSON = String(data: try JSONEncoder().encode(combinedTargets), encoding: .utf8) ?? "[]"
  let targetsShell = combinedTargets.joined(separator: " ")

  try appendOutputLine(name: "targets", value: targetsJSON, outputPath: outputPath)
  try appendOutputLine(name: "targets_shell", value: targetsShell, outputPath: outputPath)
  try appendOutputLine(name: "count", value: String(combinedTargets.count), outputPath: outputPath)

  print("extra-targets: resolved \(targetsJSON)")
}

private func selectedMode() throws -> WorkflowMode {
  guard CommandLine.arguments.count > 1 else {
    throw WorkflowHelperError.missingMode
  }
  let rawMode = CommandLine.arguments[1]
  guard let mode = WorkflowMode(rawValue: rawMode) else {
    throw WorkflowHelperError.unknownMode(rawMode)
  }
  return mode
}

private func main() throws {
  let mode = try selectedMode()
  let environment = Environment()

  switch mode {
  case .resolveExtraTargets:
    try resolveExtraTargets(environment: environment)
  case .runMakeWithTeam:
    try runMakeWithTeam(environment: environment)
  case .runMakeWithSigning:
    try runMakeWithSigning(environment: environment)
  case .runExtraTargets:
    try runExtraTargets(environment: environment)
  case .runReleaseBuild:
    try runReleaseBuild(environment: environment)
  case .validateSigningInputs:
    try validateSigningInputs(environment: environment)
  case .validateGate:
    try validateGate(environment: environment)
  case .resolveReleaseArtifacts:
    try resolveReleaseArtifacts(environment: environment)
  case .notarizeReleaseArtifacts:
    try notarizeReleaseArtifacts(environment: environment)
  case .refreshVerifyChecksums:
    try refreshVerifyChecksums(environment: environment)
  case .publishCheck:
    try publishCheck(environment: environment)
  case .publishOutstandingChecks:
    publishOutstandingChecks(environment: environment)
  }
}

do {
  try main()
} catch {
  fputs("\(error.localizedDescription)\n", stderr)
  exit(1)
}
