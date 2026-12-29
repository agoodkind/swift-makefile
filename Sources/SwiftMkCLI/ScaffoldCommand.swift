//
//  ScaffoldCommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import Foundation
import SwiftMkCore

// MARK: - ScaffoldCommand

struct ScaffoldCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "scaffold", abstract: "Create or repair shared Swift build files.")

  @Option(help: "Select the Swift project directory.") var directory = "."
  @Flag(help: "List the changes without writing files.") var dryRun = false

  func run() throws {
    Output.debug("scaffold: reading project files in \(directory)")
    let root = URL(fileURLWithPath: directory, isDirectory: true)
    let changes = try Scaffold.run(in: root, dryRun: dryRun)
    let operation = dryRun ? "would write" : "wrote"
    for path in changes {
      Output.log("scaffold: \(operation) \(path)")
    }
    if changes.isEmpty { Output.log("scaffold: all files are current.") }
  }
}
