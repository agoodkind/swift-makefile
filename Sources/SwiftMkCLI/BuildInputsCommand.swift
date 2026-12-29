//
//  BuildInputsCommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import SwiftMkCore

// MARK: - BuildInputsCommand

struct BuildInputsCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "build-inputs", abstract: "List Make prerequisites for a Swift build.")

  @Option(help: "Write changed build settings to this file.")
  var settings: String?

  @Flag(help: "Include a success marker and any prerequisite that forces a rebuild.")
  var make = false

  func run() throws {
    Output.log(try BuildInputs.prerequisites(settings: settings, make: make))
  }
}
