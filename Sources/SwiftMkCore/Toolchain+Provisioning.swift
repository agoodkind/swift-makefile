//
//  Toolchain+Provisioning.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-19.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - Xcode provisioning

extension Toolchain {
  static let provisioningFlag = "-allowProvisioningUpdates"

  struct IncompleteProvisioningKey: Error, CustomStringConvertible {
    let description =
      "Set SWIFT_MK_XCODE_KEY_PATH, SWIFT_MK_XCODE_KEY_ID and SWIFT_MK_XCODE_ISSUER_ID together."
  }

  /// Xcode uses its signed-in account unless the caller supplies an App Store Connect key.
  public static func provisioningArguments(
    enabled: Bool, environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> [String] {
    guard enabled else { return [] }
    let path = environment["SWIFT_MK_XCODE_KEY_PATH"] ?? ""
    let keyID = environment["SWIFT_MK_XCODE_KEY_ID"] ?? ""
    let issuerID = environment["SWIFT_MK_XCODE_ISSUER_ID"] ?? ""
    if path.isEmpty, keyID.isEmpty, issuerID.isEmpty {
      return [provisioningFlag]
    }
    guard !path.isEmpty, !keyID.isEmpty, !issuerID.isEmpty else {
      throw IncompleteProvisioningKey()
    }
    return [
      provisioningFlag, "-authenticationKeyPath", path, "-authenticationKeyID", keyID,
      "-authenticationKeyIssuerID", issuerID,
    ]
  }
}
