//
//  LintResources.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - LintResources

public enum LintResources {
  struct Resource {
    let name: String
    let bytes: [UInt8]
    let destinationComponents: [String]
    let interpolatesGitIdentity: Bool
  }

  static let resources: [Resource] = [
    Resource(
      name: "swiftlint.yml",
      bytes: PackageResources.swiftlint_yml,
      destinationComponents: [".make", "swiftlint.yml"],
      interpolatesGitIdentity: true),
    Resource(
      name: "swift-format.json",
      bytes: PackageResources.swift_format_json,
      destinationComponents: [".make", "swift-format.json"],
      interpolatesGitIdentity: false),
    Resource(
      name: "periphery.yml",
      bytes: PackageResources.periphery_yml,
      destinationComponents: [".make", "periphery.yml"],
      interpolatesGitIdentity: false),
    Resource(
      name: "osv-scanner.toml",
      bytes: PackageResources.osv_scanner_toml,
      destinationComponents: [".make", "osv-scanner.toml"],
      interpolatesGitIdentity: false),
    Resource(
      name: "mise.toml",
      bytes: PackageResources.mise_toml,
      destinationComponents: [".config", "mise", "conf.d", "swift-mk.toml"],
      interpolatesGitIdentity: false),
  ]

  // MARK: Embedded bytes

  private static let assets: [String: [UInt8]] = [
    "pre-commit.sh": PackageResources.pre_commit_sh,
    "help.txt": PackageResources.help_txt,
    "swift.mk": PackageResources.swift_mk,
    "makecontract-stop.mk": PackageResources.makecontract_stop_mk,
    "bootstrap.mk": PackageResources.bootstrap_mk,
    "scaffold/Makefile.tmpl": PackageResources.Makefile_tmpl,
    "scaffold/agents.md": PackageResources.agents_md,
    "scaffold/gitignore.tmpl": PackageResources.gitignore_tmpl,
    "scaffold/local.xcconfig.example": PackageResources.local_xcconfig_example,
    "scaffold/ci.yml": PackageResources.ci_yml,
    "scaffold/release.yml": PackageResources.release_yml,
  ]

  /// Returns the contents of a file that the compiler embedded in the binary.
  public static func embedded(_ name: String) -> Data? {
    if let asset = assets[name] { return Data(asset) }
    return resources.first { $0.name == name }.map { Data($0.bytes) }
  }

  public static func interpolatedSwiftlintYAML(
    template: Data,
    identity: GitIdentity
  ) throws -> Data {
    guard let templateText = String(data: template, encoding: .utf8) else {
      throw InterpolationError.utf8EncodingFailed
    }
    let patterns = identity.regexEscapedHeaderValues
    let yaml = try templateText.replacing(/\[\[([A-Z0-9_]+)\]\]/) { match in
      let key = String(match.1)
      guard let pattern = patterns[key] else { throw InterpolationError.unknownField(key) }
      return pattern
    }
    return Data(yaml.utf8)
  }

  // MARK: Materialize

  /// ensure writes embedded configuration files that are missing or differ.
  /// SwiftLint requires Git identity outside GitHub Actions. GitHub Actions
  /// disables file_header instead. The function returns false if it cannot
  /// render or write a file.
  @discardableResult
  public static func ensure(
    context: PathContext = .current(),
    gitEnvironment: [String: String] = [:],
    githubActions: String = Env.get("GITHUB_ACTIONS"),
    githubRunId: String = Env.get("GITHUB_RUN_ID")
  ) -> Bool {
    let root = URL(fileURLWithPath: context.cwd, isDirectory: true)
    var allPresent = true
    for resource in resources {
      let embedded = Data(resource.bytes)
      let data: Data
      if resource.interpolatesGitIdentity {
        switch bytesForSwiftlintYAML(
          embedded: embedded,
          context: context,
          gitEnvironment: gitEnvironment,
          githubActions: githubActions,
          githubRunId: githubRunId)
        {
        case .success(let interpolated):
          data = interpolated
        case .failure:
          allPresent = false
          continue
        }
      } else {
        data = embedded
      }
      let destination = destinationURL(for: resource, root: root, context: context)
      if !writeIfChanged(data, to: destination) {
        allPresent = false
      }
    }
    return allPresent
  }

  /// Relative SWIFT_MK_SWIFTLINT_CONFIG paths are resolved against context.pwd,
  /// because the gate passes the same value to `swiftlint --config` and
  /// swiftlint resolves it against the process working directory.
  /// Other destinations are relative to context.cwd.
  private static func destinationURL(
    for resource: Resource,
    root: URL,
    context: PathContext
  ) -> URL {
    if resource.interpolatesGitIdentity {
      let configured = Env.get("SWIFT_MK_SWIFTLINT_CONFIG")
      if !configured.isEmpty {
        if configured.hasPrefix("/") {
          return URL(fileURLWithPath: configured)
        }
        let workingDirectory = URL(fileURLWithPath: context.pwd, isDirectory: true)
        return workingDirectory.appendingPathComponent(configured)
      }
    }
    var destination = root
    for component in resource.destinationComponents {
      destination = destination.appendingPathComponent(component)
    }
    return destination
  }

  private static func writeIfChanged(_ data: Data, to destination: URL) -> Bool {
    if existingData(at: destination) == data {
      return true
    }
    let directory = destination.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true)
      try data.write(to: destination, options: .atomic)
      return true
    } catch {
      Output.error(
        "lint-resources: could not write \(destination.path): \(error)")
      return false
    }
  }

  private static func existingData(at destination: URL) -> Data? {
    do {
      return try Data(contentsOf: destination)
    } catch {
      return nil
    }
  }

  // MARK: Interpolation

  public enum InterpolationError: Error {
    case disabledRulesSectionMissing
    case unknownField(String)
    case utf8EncodingFailed
  }

  public static func swiftlintYAMLDisablingFileHeader(_ template: Data) throws -> Data {
    guard let templateText = String(data: template, encoding: .utf8) else {
      throw InterpolationError.utf8EncodingFailed
    }
    let withDisabledRule = try insertingFileHeaderIntoDisabledRules(templateText)
    let stripped = strippingFileHeaderRuleBlock(from: withDisabledRule)
    guard let data = stripped.data(using: .utf8) else {
      throw InterpolationError.utf8EncodingFailed
    }
    return data
  }

  private static func bytesForSwiftlintYAML(
    embedded: Data,
    context: PathContext,
    gitEnvironment: [String: String],
    githubActions: String,
    githubRunId: String
  ) -> Result<Data, Error> {
    if Build.isGitHubActionsCI(githubActions: githubActions, githubRunId: githubRunId) {
      do {
        let disabled = try swiftlintYAMLDisablingFileHeader(embedded)
        Output.info("lint-resources: disabled SwiftLint file_header in GitHub Actions")
        return .success(disabled)
      } catch {
        Output.error("lint-resources: could not disable SwiftLint file_header: \(error)")
        return .failure(error)
      }
    }
    let directory = checkoutDirectory(context.cwd)
    switch GitIdentity.load(directory: directory, environment: gitEnvironment) {
    case .failure(let failure):
      return .failure(failure)
    case .success(let identity):
      do {
        let interpolated = try interpolatedSwiftlintYAML(
          template: embedded, identity: identity)
        Output.info("lint-resources: interpolated SwiftLint file_header from git identity")
        return .success(interpolated)
      } catch {
        Output.error("lint-resources: could not interpolate SwiftLint YAML: \(error)")
        return .failure(error)
      }
    }
  }

  private static func insertingFileHeaderIntoDisabledRules(_ yaml: String) throws -> String {
    if yaml.contains("\n  - file_header\n") {
      return yaml
    }
    guard let markerRange = yaml.range(of: "disabled_rules:\n") else {
      throw InterpolationError.disabledRulesSectionMissing
    }
    var updated = yaml
    updated.insert(contentsOf: "  - file_header\n", at: markerRange.upperBound)
    return updated
  }

  private static func strippingFileHeaderRuleBlock(from yaml: String) -> String {
    var kept: [String] = []
    var skipping = false
    for line in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
      let text = String(line)
      if !skipping, text == "file_header:" {
        skipping = true
        continue
      }
      if skipping {
        if text.isEmpty || text.hasPrefix(" ") || text.hasPrefix("\t") {
          continue
        }
        skipping = false
      }
      kept.append(text)
    }
    return kept.joined(separator: "\n")
  }

  private static func checkoutDirectory(_ cwd: String) -> String {
    if cwd.hasSuffix("/") {
      return String(cwd.dropLast())
    }
    return cwd
  }
}
