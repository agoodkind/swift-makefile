//
//  SigningImportCommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import Foundation
import SwiftMkCore

// MARK: - SigningImportCommand

struct SigningImportCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "signing-import",
    abstract: "Import a PKCS #12 file and select one signing identity by its full name.")

  @Option(help: "Full certificate common name.") var identityName: String

  func run() throws {
    #if os(macOS)
      let result = try SigningKeychain.install(
        identityName: identityName, environment: ProcessInfo.processInfo.environment)
      Output.emitStandardOutput(result.outputs)
    #else
      throw ValidationError("Run signing-import on macOS.")
    #endif
  }
}
