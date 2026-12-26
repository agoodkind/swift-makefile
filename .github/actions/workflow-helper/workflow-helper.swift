#!/usr/bin/env swift
import CryptoKit
import Darwin
import Foundation

// Keep the reusable workflow's macOS planning, Make invocation, artifact
// resolution, notarization, checksum refresh, and stage status publishing in one
// typed Swift helper.

private enum WorkflowMode: String {
  case finalizeStageChecks = "finalize-stage-checks"
  case notarizeReleaseArtifacts = "notarize-release-artifacts"
  case planGate = "plan-gate"
  case refreshChecksums = "refresh-checksums"
  case resolveReleaseArtifacts = "resolve-release-artifacts"
  case runGateTargets = "run-gate-targets"
  case runReleaseBuild = "run-release-build"
  case verifyPublishedRelease = "verify-published-release"
}

private enum StageConclusion: String {
  case cancelled
  case failure
  case skipped
  case success

  // A commit status does not have cancelled or skipped states. A cancelled stage
  // must block a merge, and a skipped stage must satisfy a required check.
  var commitStatusState: String {
    switch self {
    case .cancelled:
      return "error"
    case .failure:
      return "failure"
    case .skipped, .success:
      return "success"
    }
  }
}

private enum WorkflowHelperError: LocalizedError {
  case directoryChangeFailed(String)
  case emptyChecksumFile
  case failedCommand(command: String, exitStatus: Int32)
  case globFailed(pattern: String, status: Int32)
  case invalidJSON(label: String, underlying: Error)
  case malformedChecksumLine(String)
  case missingEnvironmentValue(String)
  case missingMode
  case missingSigningCertificate
  case missingSigningSecret(String)
  case noArtifactsMatched
  case unknownGateKind(String)
  case unknownMode(String)

  var errorDescription: String? {
    switch self {
    case let .directoryChangeFailed(path):
      return "workflow-helper: could not change directory to '\(path)'"
    case .emptyChecksumFile:
      return "release-checksums: checksums.txt does not list any assets"
    case let .failedCommand(command, exitStatus):
      return "\(command) exited with status \(exitStatus)"
    case let .globFailed(pattern, status):
      return "resolve-release-artifacts: glob failed for '\(pattern)' with status \(status)"
    case let .invalidJSON(label, underlying):
      return "\(label) must be a JSON array of strings: \(underlying.localizedDescription)"
    case let .malformedChecksumLine(line):
      return "release-checksums: checksums.txt has a malformed line: \(line)"
    case let .missingEnvironmentValue(key):
      return "workflow-helper: \(key) is empty"
    case .missingMode:
      return "workflow-helper: expected a subcommand"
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
    case .noArtifactsMatched:
      return "notarize: no artifacts matched the notarize pattern"
    case let .unknownGateKind(kind):
      return "workflow-helper: unknown gate kind '\(kind)'"
    case let .unknownMode(mode):
      return "workflow-helper: unknown subcommand \(mode)"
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

private func boolOutput(_ flag: Bool) -> String {
  flag ? "true" : "false"
}

private func resolvedHeadSHA(environment: Environment) throws -> String {
  let explicit = environment.optional("HEAD_SHA")
  if !explicit.isEmpty {
    return explicit
  }
  let pullRequestHead = environment.optional("PR_HEAD_SHA")
  if !pullRequestHead.isEmpty {
    return pullRequestHead
  }
  return try environment.required("GITHUB_SHA")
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
  teamID: String,
  includeDMGIdentity: Bool = false
) -> [String] {
  var arguments: [String] = []
  if !certSHA1.isEmpty {
    arguments.append("CODE_SIGN_IDENTITY=\(certSHA1)")
    if includeDMGIdentity {
      arguments.append("DMG_SIGN_IDENTITY=\(certSHA1)")
    }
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

private func parseTargets(rawJSON: String, label: String) throws -> [String] {
  let rawTargets: [String]
  do {
    rawTargets = try JSONDecoder().decode([String].self, from: Data(rawJSON.utf8))
  } catch {
    throw WorkflowHelperError.invalidJSON(label: label, underlying: error)
  }

  var parsedTargets: [String] = []
  for target in rawTargets {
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
  let data = Data(text.utf8)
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

private func requiresLintTools(gate: String) -> Bool {
  if gate.hasPrefix("lint-") {
    return true
  }
  return [
    "verify", "verify-quality", "lint", "audit", "build-check",
    "quality-guard", "swiftcheck-extra",
  ].contains(gate)
}

private func planGate(environment: Environment) throws {
  let gate = try environment.required("GATE")
  let outputPath = try environment.required("GITHUB_OUTPUT")
  let releaseDryRun = environment.bool("RELEASE_DRY_RUN")
  let signRelease = environment.bool("SIGN_RELEASE")
  let importSigningCert = environment.bool("IMPORT_SIGNING_CERT")
  let installProvisioningProfile = environment.bool("INSTALL_PROVISIONING_PROFILE")
  let ciDiagnostics = environment.bool("CI_DIAGNOSTICS")
  let brewPackages = environment.optional("BREW_PACKAGES")
    .trimmingCharacters(in: .whitespacesAndNewlines)

  let kind: String
  switch gate {
  case "extra-targets":
    kind = "extra-targets"
  case "release-build":
    kind = "release-build"
  case "verify" where releaseDryRun:
    kind = "staged-verify"
  default:
    kind = "make-target"
  }

  let active: Bool
  let targetsShell: String
  if kind == "extra-targets" {
    let explicitTargets = try parseTargets(
      rawJSON: try environment.required("EXTRA_TARGETS"),
      label: "EXTRA_TARGETS"
    )
    let legacyTargets = try parseTargets(
      rawJSON: try environment.required("LEGACY_TARGETS"),
      label: "LEGACY_TARGETS"
    )
    let builtInTargets = try parseTargets(
      rawJSON: try environment.required("BUILTIN_TARGETS_JSON"),
      label: "BUILTIN_TARGETS_JSON"
    )
    let combinedTargets = collectExtraTargets(
      explicitTargets: explicitTargets,
      legacyTargets: legacyTargets,
      builtInTargets: Set(builtInTargets.map { $0.lowercased() })
    )
    active = !combinedTargets.isEmpty
    targetsShell = combinedTargets.joined(separator: " ")
  } else {
    active = true
    targetsShell = ""
  }

  if active && (importSigningCert || installProvisioningProfile) {
    try validateSigningInputs(environment: environment)
  }

  let publishStages = active && kind == "staged-verify"
  let stageStateFile: String
  if publishStages {
    let runnerTemp = try environment.required("RUNNER_TEMP")
    stageStateFile = "\(runnerTemp)/swift-mk-stage-checks.txt"
    if FileManager.default.fileExists(atPath: stageStateFile) {
      try FileManager.default.removeItem(atPath: stageStateFile)
    }
  } else {
    stageStateFile = ""
  }

  let runReleaseBuild =
    active && (kind == "release-build" || (kind == "staged-verify" && signRelease))

  try appendOutputLine(name: "active", value: boolOutput(active), outputPath: outputPath)
  try appendOutputLine(name: "kind", value: kind, outputPath: outputPath)
  try appendOutputLine(name: "targets_shell", value: targetsShell, outputPath: outputPath)
  try appendOutputLine(
    name: "install_brew",
    value: boolOutput(active && !brewPackages.isEmpty),
    outputPath: outputPath
  )
  try appendOutputLine(
    name: "install_lint_tools",
    value: boolOutput(active && requiresLintTools(gate: gate)),
    outputPath: outputPath
  )
  try appendOutputLine(
    name: "import_cert",
    value: boolOutput(active && importSigningCert),
    outputPath: outputPath
  )
  try appendOutputLine(
    name: "install_profile",
    value: boolOutput(active && installProvisioningProfile),
    outputPath: outputPath
  )
  try appendOutputLine(
    name: "instrument",
    value: boolOutput(active && ciDiagnostics),
    outputPath: outputPath
  )
  try appendOutputLine(
    name: "run_targets",
    value: boolOutput(active && kind != "release-build"),
    outputPath: outputPath
  )
  try appendOutputLine(
    name: "run_release_build",
    value: boolOutput(runReleaseBuild),
    outputPath: outputPath
  )
  try appendOutputLine(
    name: "publish_stages",
    value: boolOutput(publishStages),
    outputPath: outputPath
  )
  try appendOutputLine(name: "stage_state_file", value: stageStateFile, outputPath: outputPath)
}

private func runGateTargets(environment: Environment) throws {
  let signingArguments = makeSigningArguments(
    certSHA1: environment.optional("CERT_SHA1"),
    codeSignKeychain: environment.optional("CODE_SIGN_KEYCHAIN"),
    teamID: environment.optional("TEAM_ID")
  )
  let makeArgs = environment.optional("MAKE_ARGS")
  let setupTarget = environment.optional("SETUP_TARGET")

  if !setupTarget.isEmpty {
    try runCommand(
      executable: "make",
      arguments: makeArguments(
        target: setupTarget,
        makeArgs: makeArgs,
        signingArguments: signingArguments
      )
    )
  }

  let kind = try environment.required("GATE_KIND")
  switch kind {
  case "make-target":
    let target = try environment.required("GATE")
    try runCommand(
      executable: "make",
      arguments: makeArguments(
        target: target,
        makeArgs: makeArgs,
        signingArguments: signingArguments
      )
    )
  case "extra-targets":
    let rawExtraTargets = try environment.required("EXTRA_TARGETS_SHELL")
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
  case "staged-verify":
    let headSHA = try resolvedHeadSHA(environment: environment)
    let repository = try environment.required("GITHUB_REPOSITORY")
    let stageStateFile = try environment.required("STAGE_STATE_FILE")
    let stages: [(String, String)] = [
      ("verify-build", "Build"),
      ("verify-test", "Tests"),
      ("verify-quality", "Quality"),
    ]
    for (target, checkName) in stages {
      try runCommand(
        executable: "make",
        arguments: makeArguments(
          target: target,
          makeArgs: makeArgs,
          signingArguments: signingArguments
        )
      )
      publishStageStatus(
        name: checkName,
        conclusion: .success,
        headSHA: headSHA,
        repository: repository
      )
      try appendOutputText("\(checkName)\n", outputPath: stageStateFile)
    }
  default:
    throw WorkflowHelperError.unknownGateKind(kind)
  }
}

private func finalizeStageChecks(environment: Environment) throws {
  let headSHA = try resolvedHeadSHA(environment: environment)
  let repository = try environment.required("GITHUB_REPOSITORY")
  let stageStateFile = try environment.required("STAGE_STATE_FILE")
  let signRelease = environment.bool("SIGN_RELEASE")
  let targetsOutcome = environment.optional("TARGETS_OUTCOME")
  let releaseOutcome = environment.optional("RELEASE_OUTCOME")

  var completed = Set<String>()
  if FileManager.default.fileExists(atPath: stageStateFile) {
    let contents = try String(contentsOfFile: stageStateFile, encoding: .utf8)
    for line in contents.split(whereSeparator: \.isNewline) {
      completed.insert(String(line))
    }
  }

  let verifyStages = ["Build", "Tests", "Quality"]
  if verifyStages.allSatisfy({ completed.contains($0) }) {
    let releaseConclusion: StageConclusion
    if !signRelease {
      releaseConclusion = .skipped
    } else if releaseOutcome == "success" {
      releaseConclusion = .success
    } else if releaseOutcome == "cancelled" {
      releaseConclusion = .cancelled
    } else {
      releaseConclusion = .failure
    }
    publishStageStatus(
      name: "Release dry run",
      conclusion: releaseConclusion,
      headSHA: headSHA,
      repository: repository
    )
    return
  }

  var conclusion: StageConclusion = targetsOutcome == "cancelled" ? .cancelled : .failure
  for stageName in ["Build", "Tests", "Quality", "Release dry run"] {
    if completed.contains(stageName) {
      continue
    }
    publishStageStatus(
      name: stageName,
      conclusion: conclusion,
      headSHA: headSHA,
      repository: repository
    )
    conclusion = .cancelled
  }
}

private func runReleaseBuild(environment: Environment) throws {
  let buildTarget = try environment.required("BUILD_TARGET")
  let distDir = try environment.required("SWIFT_MK_DIST_DIR")
  let outputPath = try environment.required("GITHUB_OUTPUT")
  let makeArgs = environment.optional("MAKE_ARGS")
  let signingArguments = makeSigningArguments(
    certSHA1: environment.optional("CERT_SHA1"),
    codeSignKeychain: environment.optional("CODE_SIGN_KEYCHAIN"),
    teamID: environment.optional("TEAM_ID"),
    includeDMGIdentity: true
  )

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
  var environmentOverrides: [String: String] = ["SWIFT_MK_DIST_DIR": distDir]
  var unsetKeys: [String] = []
  for key in optionalEnvironmentKeys {
    let value = environment.optional(key)
    if value.isEmpty {
      unsetKeys.append(key)
    } else {
      environmentOverrides[key] = value
    }
  }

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

  let sbomSubjectPath = environment.optional("SBOM_SUBJECT_PATH")
  let notarizePattern = environment.optional("NOTARIZE_PATTERN")
  let generateSBOM = !sbomSubjectPath.isEmpty
  let sbomPath: String
  if generateSBOM {
    let releaseTag = environment.optional("RELEASE_TAG")
    let artifactVersion = environment.optional("ARTIFACT_VERSION")
    let sbomTag = releaseTag.isEmpty ? artifactVersion : releaseTag
    if sbomTag.isEmpty {
      throw WorkflowHelperError.missingEnvironmentValue("RELEASE_TAG")
    }
    sbomPath = "\(distDir)/sbom-\(sbomTag).spdx.json"
  } else {
    sbomPath = ""
  }

  try appendOutputLine(
    name: "generate_sbom", value: boolOutput(generateSBOM), outputPath: outputPath)
  try appendOutputLine(name: "sbom_path", value: sbomPath, outputPath: outputPath)
  try appendOutputLine(
    name: "resolve_artifacts",
    value: boolOutput(!notarizePattern.isEmpty),
    outputPath: outputPath
  )
}

private func resolveReleaseArtifacts(environment: Environment) throws {
  let distDir = try environment.required("DIST_DIR")
  let notarizePattern = try environment.required("NOTARIZE_PATTERN")
  let outputPath = try environment.required("GITHUB_OUTPUT")
  let shouldNotarize = environment.bool("NOTARIZE")
  let shouldAttest = environment.bool("ATTEST")
  let hasSBOM = !environment.optional("SBOM_SUBJECT_PATH").isEmpty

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

  var lines = ["list<<ARTIFACTS_EOF"]
  lines.append(contentsOf: matchedArtifacts)
  lines.append("ARTIFACTS_EOF")
  try appendOutputText(lines.joined(separator: "\n") + "\n", outputPath: outputPath)
  try appendOutputLine(name: "notarize", value: boolOutput(shouldNotarize), outputPath: outputPath)
  try appendOutputLine(
    name: "attest_provenance",
    value: boolOutput(shouldAttest && !matchedArtifacts.isEmpty),
    outputPath: outputPath
  )
  try appendOutputLine(
    name: "attest_sbom",
    value: boolOutput(shouldAttest && hasSBOM && !matchedArtifacts.isEmpty),
    outputPath: outputPath
  )
}

private func notarizeReleaseArtifacts(environment: Environment) throws {
  let swiftMkBin = try environment.required("SWIFT_MK_BIN")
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

private func refreshChecksums(environment: Environment) throws {
  let distDir = try environment.required("DIST_DIR")
  let checksumsPath = (distDir as NSString).appendingPathComponent("checksums.txt")

  guard FileManager.default.fileExists(atPath: checksumsPath) else {
    print("release-checksums: \(distDir) does not contain checksums.txt; refresh skipped")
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
}

private func verifyPublishedRelease(environment: Environment) throws {
  let swiftMkBin = try environment.required("SWIFT_MK_BIN")
  let repository = try environment.required("RELEASE_REPO")
  let releaseTag = try environment.required("RELEASE_TAG")
  let assetTemplate = try environment.required("RELEASE_ASSET_TEMPLATE")
  let artifactVersion = try environment.required("ARTIFACT_VERSION")
  let releaseBinary = environment.optional("RELEASE_BINARY")
  let releaseTeamID = environment.optional("RELEASE_TEAM_ID")
  let requireSignature = environment.bool("REQUIRE_SIGNATURE")

  let releaseAsset = assetTemplate.replacingOccurrences(
    of: "__ARTIFACT_VERSION__",
    with: artifactVersion
  )
  var arguments = [
    "verify-release",
    "--repo", repository,
    "--tag", releaseTag,
    "--asset", releaseAsset,
  ]
  if !releaseBinary.isEmpty {
    arguments.append(contentsOf: ["--binary", releaseBinary])
  }
  if !releaseTeamID.isEmpty {
    arguments.append(contentsOf: ["--team-id", releaseTeamID])
  }
  arguments.append(requireSignature ? "--require-signature" : "--no-require-signature")

  let maxAttempts = 5
  let retryDelaySeconds: UInt32 = 15
  for attempt in 1...maxAttempts {
    do {
      try runCommand(executable: swiftMkBin, arguments: arguments)
      return
    } catch {
      if attempt == maxAttempts {
        throw error
      }
      Darwin.sleep(retryDelaySeconds)
    }
  }
}

// GitHub can store a check run in the check suite of an unrelated workflow.
// A commit status does not belong to a check suite.
private func publishStageStatus(
  name checkName: String,
  conclusion: StageConclusion,
  headSHA: String,
  repository: String
) {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = [
    "gh", "api", "repos/\(repository)/statuses/\(headSHA)",
    "--method", "POST",
    "--field", "context=\(checkName)",
    "--field", "state=\(conclusion.commitStatusState)",
    "--field", "description=\(conclusion.rawValue)",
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
  case .finalizeStageChecks:
    try finalizeStageChecks(environment: environment)
  case .notarizeReleaseArtifacts:
    try notarizeReleaseArtifacts(environment: environment)
  case .planGate:
    try planGate(environment: environment)
  case .refreshChecksums:
    try refreshChecksums(environment: environment)
  case .resolveReleaseArtifacts:
    try resolveReleaseArtifacts(environment: environment)
  case .runGateTargets:
    try runGateTargets(environment: environment)
  case .runReleaseBuild:
    try runReleaseBuild(environment: environment)
  case .verifyPublishedRelease:
    try verifyPublishedRelease(environment: environment)
  }
}

do {
  try main()
} catch {
  fputs("\(error.localizedDescription)\n", stderr)
  exit(1)
}
