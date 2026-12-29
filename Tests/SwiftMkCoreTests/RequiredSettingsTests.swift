//
//  RequiredSettingsTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Testing

@testable import SwiftMkCore

// MARK: - RequiredSettingsTests

enum RequiredSettingsTests {
  @Test
  static func reportsOnlyMissingAndEmptySettingsInDeclarationOrder() {
    let missing = RequiredSettings.missing(
      names: ["TEAM", "IDENTITY", "PROFILE", "KEY", "ISSUER"],
      environment: ["TEAM": " ", "PROFILE": "local", "KEY": ""],
      localXcconfig: ["TEAM": "configured", "ISSUER": "\t"])
    #expect(missing == ["IDENTITY", "KEY", "ISSUER"])
  }

  @Test
  static func suggestsTheOriginalCommandAndKeepsTheMakefileIntact() {
    let message = RequiredSettings.message(missing: ["DEVELOPMENT_TEAM"], command: "deploy")
    #expect(
      message == """
        swift-mk: this build needs DEVELOPMENT_TEAM, and it is not set.
          Set it in ~/.zshenv.local, then open a new shell.
          Then run: make deploy
          Do not edit the Makefile or skip lint to continue.
        """)
  }
}
