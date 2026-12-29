//
//  ToolchainCommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-06.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import Foundation
import SwiftMkCore

// MARK: - ToolchainCommand

/// `swift-mk toolchain <op>`: the only CLI surface that spawns tuist, xcodegen,
/// xcodebuild, or the `swift` package manager. Make consumers route
/// generate/install/build/test/clean and dev-tool runs through here so no consumer
/// Makefile names the build toolchain or raw `swift` directly.
struct ToolchainCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "toolchain",
    abstract: "Drive the Xcode toolchain (tuist/xcodegen/xcodebuild) and SwiftPM.",
    subcommands: [
      ToolchainGenerate.self, ToolchainInstall.self, ToolchainBuild.self,
      ToolchainBuildForTesting.self, ToolchainTest.self,
      ToolchainAnalyze.self,
      ToolchainVersion.self, ToolchainDownloadComponent.self,
      ToolchainSwiftPM.self, ToolchainRunTool.self,
    ]
  )
}

private func resolveGenerator(_ raw: String) throws -> Toolchain.Generator {
  guard let value = Toolchain.Generator(rawValue: raw) else {
    throw ValidationError("unknown generator '\(raw)'; use tuist or xcodegen")
  }
  return value
}

private func toolchainExit(_ status: Int32) throws {
  if status != 0 {
    Output.error("toolchain: command exited with status \(status)")
    throw ExitCode(status)
  }
}

private func parseBuildSettings(_ settings: [String]) throws -> [String: String] {
  var extra: [String: String] = [:]
  for pair in settings {
    guard let equals = pair.firstIndex(of: "=") else {
      throw ValidationError("build setting '\(pair)' must be KEY=value")
    }
    extra[String(pair[..<equals])] = String(pair[pair.index(after: equals)...])
  }
  return extra
}

// MARK: - ToolchainRequestOptions

/// Shared options for build and test. `--project` is required for xcodegen; the
/// tuist path drives its own workspace and needs only the scheme.
struct ToolchainRequestOptions: ParsableArguments {
  @Option(name: .long, help: "Project generator: tuist or xcodegen.")
  var generator: String = "tuist"

  @Option(name: .long, help: "Scheme to build or test.")
  var scheme: String

  @Option(name: .long, help: "Build configuration.")
  var configuration: String = "Debug"

  @Option(name: .long, help: "Path to the .xcworkspace (required for tuist build).")
  var workspace: String?

  @Option(name: .long, help: "Path to the .xcodeproj (required for xcodegen).")
  var project: String?

  @Option(name: .long, help: "xcodebuild -destination value.")
  var destination: String?

  @Option(name: .customLong("derived-data-path"), help: "xcodebuild -derivedDataPath value.")
  var derivedDataPath: String?

  @Flag(name: .long, help: "Allow Xcode to create or update signing profiles with Apple.")
  var allowProvisioningUpdates = false

  @Argument(help: "Extra KEY=value build settings.")
  var settings: [String] = []

  func request(forTest: Bool = false) throws -> Toolchain.Request {
    let resolvedGenerator = try resolveGenerator(generator)
    if resolvedGenerator == .xcodegen, project == nil {
      throw ValidationError("xcodegen requires --project")
    }
    // ArgumentParser includes flags after -- in the positional values.
    let start = forTest ? settings.firstIndex { $0.hasPrefix("-") } : nil
    let split = start ?? settings.endIndex
    let extra = try parseBuildSettings(Array(settings[..<split]))
    let flags = try Toolchain.provisioningArguments(enabled: allowProvisioningUpdates)
    let request = Toolchain.Request(
      generator: resolvedGenerator,
      scheme: scheme,
      configuration: configuration,
      workspace: workspace,
      project: project,
      destination: destination,
      derivedDataPath: derivedDataPath,
      extraSettings: extra,
      extraArguments: flags + settings[split...],
      cacheArguments: cacheArguments()
    )
    if let key = Toolchain.forbiddenSigningSetting(in: request) {
      throw ValidationError(
        "build setting '\(key)' is forbidden; swift-mk owns code signing via "
          + "XCODE_XCCONFIG_FILE and a command-line setting would beat it. Remove it "
          + "and set the identity and team through the swift-mk signing source.")
    }
    return request
  }

  private func cacheArguments() -> [String] {
    let environment = ProcessInfo.processInfo.environment
    if let configured = environment["SWIFT_MK_XCODEBUILD_ARGS"] {
      return Env.words(configured)
    }
    return BuildSettings.xcodeArguments(
      environment: environment, majorVersion: ToolchainInfo.xcodeMajorVersion())
  }
}

// MARK: - ToolchainGenerate

struct ToolchainGenerate: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "generate")
  @Option(name: .long) var generator: String = "tuist"

  /// Extra generator flags forwarded verbatim, e.g. `-- --cache-profile none` for a
  /// consumer whose `tuist generate` needs them. Pass them after `--`.
  @Argument(help: "Extra generator arguments (after --), e.g. --cache-profile none.")
  var passthrough: [String] = []

  func run() throws {
    try toolchainExit(Toolchain.generate(resolveGenerator(generator), extraArguments: passthrough))
  }
}

// MARK: - ToolchainInstall

struct ToolchainInstall: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "install")
  @Option(name: .long) var generator: String = "tuist"

  func run() throws {
    try toolchainExit(Toolchain.installDependencies(resolveGenerator(generator)))
  }
}

// MARK: - ToolchainBuild

struct ToolchainBuild: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "build")
  @OptionGroup var options: ToolchainRequestOptions

  @Flag(name: .long, help: "Run `clean` before `build`. Requires --log-path.")
  var clean = false

  @Option(
    name: .customLong("log-path"),
    help: "Write the full xcodebuild output to this file for `swiftlint analyze` to read.")
  var logPath: String?

  func run() throws {
    let request = try options.request()
    if let logPath {
      try toolchainExit(Toolchain.buildWritingLog(request, logPath: logPath, clean: clean))
      return
    }
    if clean {
      throw ValidationError("--clean requires --log-path")
    }
    try toolchainExit(Toolchain.build(request))
  }
}

// MARK: - ToolchainBuildForTesting

struct ToolchainBuildForTesting: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "build-for-testing")
  @OptionGroup var options: ToolchainRequestOptions

  func run() throws { try toolchainExit(Toolchain.buildForTesting(options.request())) }
}

// MARK: - ToolchainTest

struct ToolchainTest: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "test",
    discussion: "Pass Xcode test flags after --, for example -- -only-testing:Suite/Case.")
  @OptionGroup var options: ToolchainRequestOptions

  func run() throws { try toolchainExit(Toolchain.test(options.request(forTest: true))) }
}

// MARK: - ToolchainAnalyze

struct ToolchainAnalyze: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "analyze")
  @OptionGroup var options: ToolchainRequestOptions

  func run() throws { try toolchainExit(Toolchain.analyze(options.request())) }
}

// MARK: - ToolchainVersion

struct ToolchainVersion: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "version")

  func run() { Output.log(Toolchain.version()) }
}

// MARK: - ToolchainDownloadComponent

struct ToolchainDownloadComponent: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "download-component")

  @Argument(help: "The on-demand Xcode component to download.")
  var component: String

  func run() throws { try toolchainExit(Toolchain.downloadComponent(component)) }
}

// MARK: - SwiftPMRequestOptions

/// Shared options for the `swiftpm` subcommands and `run-tool`. The `swift` package
/// manager only knows `debug`/`release`, so the Xcode-style `--configuration` name is
/// lowered: any value containing "release" selects release, everything else debug.
struct SwiftPMRequestOptions: ParsableArguments {
  @Option(
    name: .customLong("package-path"),
    help: "SwiftPM --package-path (default: the current directory's package).")
  var packagePath: String?

  @Option(name: .long, help: "Build configuration (Debug or Release).")
  var configuration: String = "Debug"

  @Option(name: .long, help: "SwiftPM --product to build or run.")
  var product: String?

  func swiftPMConfiguration() -> SwiftPM.Configuration {
    configuration.lowercased().contains("release") ? .release : .debug
  }

  func request(extraArguments: [String] = []) -> SwiftPM.Request {
    let environment = ProcessInfo.processInfo.environment
    var cache: [String: String] = [:]
    if Env.get("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED").isEmpty {
      cache = BuildSettings.resolve(environment: environment, toolchain: .detect())
        .filter { $0.key.hasPrefix("SWIFT_MK_SWIFTPM_") }
    }
    return SwiftPM.Request(
      packagePath: packagePath,
      configuration: swiftPMConfiguration(),
      product: product,
      extraArguments: extraArguments,
      environment: cache)
  }
}

// MARK: - ToolchainSwiftPM

/// `swift-mk toolchain swiftpm <op>`: the only CLI surface that drives `swift build`,
/// `swift test`, and `swift run`, the SwiftPM peer of the xcodebuild subcommands. A
/// make consumer routes its SwiftPM build/test through here so no consumer Makefile
/// names raw `swift`.
struct ToolchainSwiftPM: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "swiftpm",
    abstract: "Drive the swift package manager (build/test/run) through the engine.",
    subcommands: [
      SwiftPMBuild.self, SwiftPMTest.self, SwiftPMRun.self, SwiftPMBinPath.self,
      SwiftPMCacheArgs.self, SwiftPMClean.self,
    ]
  )
}

// MARK: - SwiftPMBuild

struct SwiftPMBuild: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "build")
  @OptionGroup var options: SwiftPMRequestOptions

  @Argument(help: "Extra swift build arguments (after --).")
  var passthrough: [String] = []

  func run() throws {
    try toolchainExit(SwiftPM.build(options.request(extraArguments: passthrough)))
  }
}

// MARK: - SwiftPMTest

struct SwiftPMTest: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "test")
  @OptionGroup var options: SwiftPMRequestOptions

  @Flag(name: .customLong("build-tests"), help: "Run `swift build --build-tests` first.")
  var buildTests = false

  @Flag(name: .customLong("skip-build"), help: "Pass --skip-build to swift test.")
  var skipBuild = false

  @Option(name: .long, help: "Pass --filter to swift test.")
  var filter: String?

  @Argument(help: "Extra swift test arguments (after --).")
  var passthrough: [String] = []

  func run() throws {
    let request = SwiftPM.TestRequest(
      package: options.request(extraArguments: passthrough),
      buildTests: buildTests,
      skipBuild: skipBuild,
      filter: filter)
    try toolchainExit(SwiftPM.test(request))
  }
}

// MARK: - SwiftPMRun

struct SwiftPMRun: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "run")
  @OptionGroup var options: SwiftPMRequestOptions

  @Argument(help: "Arguments forwarded to the product (after --).")
  var arguments: [String] = []

  func run() throws {
    guard let product = options.product else {
      throw ValidationError("swiftpm run requires --product")
    }
    Output.debug("swiftpm run: \(product)")
    try toolchainExit(SwiftPM.run(options.request(), arguments: arguments))
  }
}

// MARK: - SwiftPMBinPath

struct SwiftPMBinPath: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "bin-path")
  @OptionGroup var options: SwiftPMRequestOptions

  func run() throws {
    Output.debug("swiftpm bin-path")
    guard let path = SwiftPM.binPath(options.request()) else {
      throw ExitCode(1)
    }
    Output.log(path)
  }
}

// MARK: - SwiftPMCacheArgs

struct SwiftPMCacheArgs: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "cache-args",
    abstract: "Print the engine's SwiftPM cache and compilation-cache flags, one per line.")
  @OptionGroup var options: SwiftPMRequestOptions

  func run() {
    for argument in SwiftPM.cacheArguments(for: options.request()) {
      Output.log(argument)
    }
  }
}

// MARK: - SwiftPMClean

struct SwiftPMClean: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "clean")
  @OptionGroup var options: SwiftPMRequestOptions

  func run() throws {
    Output.debug("swiftpm clean")
    try toolchainExit(SwiftPM.clean(options.request()))
  }
}

// MARK: - ToolchainRunTool

/// `swift-mk toolchain run-tool --package-path P --product X -- <args>`: build a
/// SwiftPM dev-tool product through the engine, then run it as a child process and wait
/// for it to exit. This replaces a consumer's hand-rolled bootstrap wrapper
/// (`swift Tools/<tool>.swift`), so the dev tool's compile is gated and serialized like
/// every other build instead of a raw `swift build` that races the worktree's `.build`.
struct ToolchainRunTool: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "run-tool",
    abstract: "Build a SwiftPM dev-tool product through the engine, then run it.")
  @OptionGroup var options: SwiftPMRequestOptions

  @Argument(help: "Arguments forwarded to the dev tool (after --).")
  var arguments: [String] = []

  func run() throws {
    guard let product = options.product else {
      throw ValidationError("run-tool requires --product")
    }
    Output.debug("toolchain run-tool: \(product)")
    try toolchainExit(SwiftPM.run(options.request(), arguments: arguments))
  }
}

// MARK: - BuildToolingAuditCommand

/// `swift-mk build-tooling-audit [paths...]`: the make-side half of the build-tooling
/// ban. Fails when a consumer make file invokes tuist/xcodegen/xcodebuild directly
/// instead of routing through `$(SWIFT_MK_BIN) toolchain`. Defaults to `Makefile`.
struct BuildToolingAuditCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "build-tooling-audit",
    abstract: "Fail when a consumer make file invokes the build toolchain directly."
  )

  @Argument(help: "Make files to scan (default: Makefile).")
  var paths: [String] = []

  func run() throws {
    let scanned = paths.isEmpty ? ["Makefile"] : paths
    let findings = BuildToolingAudit.scan(paths: scanned)
    for finding in findings {
      Output.logError(finding.rendered)
    }
    if !findings.isEmpty {
      throw ExitCode(1)
    }
  }
}
