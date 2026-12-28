//
//  MakeCommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import SwiftMkCore

// MARK: - MakeCommand

struct MakeCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "make", abstract: "Run a shared Make target.")

  @Argument var target: String

  func run() throws {
    Output.debug("make: running \(target)")
    let status = try MakeTarget.run(target)
    if status != 0 { throw ExitCode(status) }
  }
}
