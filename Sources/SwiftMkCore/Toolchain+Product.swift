//
//  Toolchain+Product.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - Product builds

extension Toolchain {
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

  static let versionResolutionFailureStatus: Int32 = 1

  /// Product builds fill empty version settings and preserve explicit overrides.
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
      extraArguments: request.extraArguments,
      cacheArguments: request.cacheArguments)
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
