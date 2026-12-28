//
//  BuildPipeline.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - BuildPipeline

public struct BuildPipeline {
  public enum Kind: String {
    case build
    case verifyBuild = "verify-build"
    case verifyTest = "verify-test"
    case verifyQuality = "verify-quality"
    case release = "release-build"
  }

  struct Steps {
    var settings: (String) -> Bool = BuildSettings.prepare
    var generate: () -> Bool = Lint.generate
    var configureSigning: () -> Bool = PipelineSigning.configure
    var verifiedRun: () -> Bool = {
      CIProof.live.isValid(environment: ProcessInfo.processInfo.environment)
    }
    var lint: () -> Bool = { Lint.runBuildCheck(context: .current(), stage: .build) }
    var lock: (() -> Int32) -> Int32 = { BuildLock.withLock($0) }
    var compile: (String) -> Int32 = Build.compile
    var sign: () -> Bool = PipelineSigning.sign
    var verify: () -> Bool = PipelineSigning.verify
    var verifyProducts: () -> Bool = PipelineSigning.verifyProducts
    var prepareRelease: () -> Bool = MakeRelease.prepareDirectory
    var hasArtifacts: () -> Bool = MakeRelease.hasArtifacts
    var quality: () -> Int32 = BuildPipeline.verifyQuality
  }

  private let command: String?
  private let target: String?
  private let steps: Steps

  public init(command: String? = nil, target: String? = nil) {
    self.init(command: command, steps: Steps(), target: target)
  }

  init(command: String?, steps: Steps, target: String? = nil) {
    self.target = target
    self.command = command
    self.steps = steps
  }

  public func run(_ kind: Kind) -> Int32 {
    if kind != .verifyQuality, !steps.settings(target ?? kind.rawValue) { return 1 }
    switch kind {
    case .verifyTest:
      return verifyTest()
    case .verifyQuality:
      return steps.quality()
    case .build, .verifyBuild, .release:
      return build(kind)
    }
  }

  private func build(_ kind: Kind) -> Int32 {
    let selected = projectCommand(kind)
    guard !selected.isEmpty else {
      Output.error("\(kind.rawValue): configure the project command before building.")
      return 1
    }
    guard steps.generate(), steps.configureSigning() else { return 1 }
    if steps.verifiedRun() {
      Output.info("build: GitHub verified the workflow run. The quality stage checks lint.")
    } else if !steps.lint() {
      return Toolchain.gateFailureStatus
    }
    return steps.lock {
      if kind == .release, !steps.prepareRelease() { return 1 }
      let status = steps.compile(selected)
      guard status == 0 else { return status }
      switch kind {
      case .release:
        return steps.hasArtifacts() ? 0 : 1
      case .verifyBuild:
        return steps.verifyProducts() ? 0 : 1
      default:
        return steps.sign() && steps.verify() ? 0 : 1
      }
    }
  }

  private func projectCommand(_ kind: Kind) -> String {
    switch kind {
    case .verifyBuild:
      return Env.get("SWIFT_VERIFY_BUILD_CMD", Build.resolvedBuildCommand(command))
    case .release:
      return command ?? Env.get("SWIFT_MK_RELEASE_BUILD_CMD")
    default:
      return Build.resolvedBuildCommand(command)
    }
  }

  private func verifyTest() -> Int32 {
    let test = Env.get("SWIFT_VERIFY_TEST_CMD", Env.get("SWIFT_TEST_CMD"))
    guard !test.isEmpty else {
      Output.error("verify-test: set SWIFT_VERIFY_TEST_CMD or SWIFT_TEST_CMD.")
      return 1
    }
    return steps.lock { steps.compile(test) }
  }

  private static func verifyQuality() -> Int32 {
    // The verify build already generated the project in this checkout.
    guard Lint.runLint(context: .current(), stage: .quality) else { return 1 }
    return Lint.runAudit(context: .current()) ? 0 : 1
  }
}

// MARK: - PipelineSigning

enum PipelineSigning {
  private static var paths: [String] {
    [Env.get("SWIFT_MK_VERIFY_XCCONFIG", SigningBuildConfig.defaultLocalXcconfigPath)]
  }

  private static func option(_ name: String) -> String? {
    let value = Env.get(name)
    return value.isEmpty ? nil : value
  }

  static func configure() -> Bool {
    let inputs = SigningBuildConfig.resolvedInputs(localXcconfigPaths: paths)
    if Env.get("XCODE_XCCONFIG_FILE").isEmpty, !inputs.identity.isEmpty || !inputs.team.isEmpty {
      guard SigningBuildConfig.applyEnvironmentOverride(localXcconfigPaths: paths) != nil else {
        return false
      }
    }
    guard let workspace = option("SWIFT_MK_VERIFY_WORKSPACE"),
      let scheme = option("SWIFT_MK_VERIFY_SCHEME")
    else { return true }
    return SigningVerification.verifySettings(
      workspace: workspace,
      scheme: scheme,
      configuration: option("SWIFT_MK_VERIFY_CONFIGURATION"),
      localXcconfigPaths: paths)
  }

  static func sign() -> Bool {
    Output.debug("build: checking product signing requirements")
    let products = Env.shellWords(Env.get("SWIFT_MK_SIGN_PRODUCTS"))
    let bundles = option("SWIFT_MK_SIGN_BUNDLES_DIR")
    guard !products.isEmpty || bundles != nil else { return true }
    guard !SigningBuildConfig.resolvedInputs(localXcconfigPaths: paths).identity.isEmpty else {
      return true
    }
    return Codesign.run(
      paths: products,
      mode: .binary,
      identifier: option("SWIFT_MK_SIGN_IDENTIFIER"),
      identifierPrefix: option("SWIFT_MK_SIGN_IDENTIFIER_PREFIX"),
      bundlesDirectory: bundles,
      localXcconfigPaths: paths)
  }

  static func verify() -> Bool {
    let artifacts = Env.shellWords(Env.get("SWIFT_MK_VERIFY_SIGNING_PATHS"))
    if !artifacts.isEmpty,
      !SigningVerification.verifyArtifacts(paths: artifacts, localXcconfigPaths: paths)
    {
      return false
    }
    return verifyProducts()
  }

  static func verifyProducts() -> Bool {
    let roots = Env.shellWords(Env.get("SWIFT_MK_VERIFY_SIGNING_ROOTS"))
    return roots.isEmpty
      || SigningVerification.verifyProducts(roots: roots, localXcconfigPaths: paths)
  }
}
