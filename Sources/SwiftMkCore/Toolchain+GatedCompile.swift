//
//  Toolchain+GatedCompile.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation

extension Toolchain {
  @discardableResult
  public static func build(_ request: Request, receipt: GateReceipt) -> Int32 {
    _ = receipt
    return build(request)
  }

  static func compileProduct(_ request: Request) -> Int32 {
    Output.debug("toolchain: product build scheme=\(request.scheme)")
    if let rejection = rejectionForSigningOverride(request) {
      return rejection
    }
    let stamped: Request
    do {
      stamped = try versionStamped(request)
    } catch {
      Output.error("toolchain: could not resolve the build version: \(error)")
      return versionResolutionFailureStatus
    }
    return runXcodebuildForwarding(
      stamped, actions: ["build"], environment: signingEnvironment())
  }

  /// The exit status a product build returns when the version cannot be resolved,
  /// so a version problem fails the build rather than shipping an unstamped bundle.
  static let versionResolutionFailureStatus: Int32 = 1

  /// Return a copy of the request with `MARKETING_VERSION` and
  /// `CURRENT_PROJECT_VERSION` injected from the resolved version, so the built
  /// bundle carries a real version on every product build. A key the caller already
  /// supplied with a non-empty value wins and is left untouched, so a release build
  /// that passes the version explicitly, or a consumer that overrides it, is
  /// unaffected; an empty value counts as missing and is stamped. Only the product
  /// build injects the version; test and analyze builds are unchanged. Throws only
  /// when it must inject an overlong build number, so the build fails loudly.
  static func versionStamped(_ request: Request) throws -> Request {
    let present = Set(
      request.extraSettings
        .filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        .keys.map { $0.uppercased() })
    let missing = Set(VersionMeta.injectableKeys.filter { !present.contains($0) })
    guard !missing.isEmpty else {
      return request
    }
    let injected = try VersionMeta.injectionSettings(forMissing: missing)
    guard !injected.isEmpty else {
      return request
    }
    var settings = request.extraSettings
    for (key, value) in injected {
      settings[key] = value
    }
    return Request(
      generator: request.generator,
      scheme: request.scheme,
      configuration: request.configuration,
      workspace: request.workspace,
      project: request.project,
      destination: request.destination,
      derivedDataPath: request.derivedDataPath,
      extraSettings: settings,
      extraArguments: request.extraArguments)
  }

  // MARK: Static analysis

  @discardableResult
  public static func analyze(_ request: Request) -> Int32 {
    if let rejection = rejectionForSigningOverride(request) {
      return rejection
    }
    return runXcodebuildForwarding(
      request, actions: ["analyze"], environment: signingEnvironment())
  }
}
