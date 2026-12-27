//
//  ToolchainReceiptTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ToolchainReceiptTests

enum ToolchainReceiptTests {}

@Test
func toolchainBuildWithReceiptRejectsSigningOverrides() {
  let request = Toolchain.Request(
    generator: .tuist,
    scheme: "App",
    workspace: "App.xcworkspace",
    extraSettings: ["CODE_SIGN_IDENTITY": "Developer ID Application"]
  )
  #expect(
    Toolchain.build(request, receipt: GateReceipt())
      == Toolchain.signingOverrideRejectionStatus)
}
