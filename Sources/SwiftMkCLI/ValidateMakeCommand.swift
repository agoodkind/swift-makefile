//
//  ValidateMakeCommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import SwiftMkCore

// MARK: - ValidateMakeCommand

struct ValidateMakeCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "validate-make",
    abstract: "Check whether a project replaces a shared Make recipe.")

  @Option(name: .customLong("make-pid")) var makePID: Int32
  @Option(name: .long) var sharedFile: String

  func run() throws {
    do {
      try RecipeContract.validate(makePID: makePID, sharedFile: sharedFile)
      Output.emitStandardOutput("ok\n")
    } catch {
      Output.emitStandardError("swift-mk: \(error)\n")
      throw ExitCode.failure
    }
  }
}
