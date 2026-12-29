//
//  ProvisionBundleCommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import Foundation
import SwiftMkCore

// MARK: - ProvisionBundleCommand

struct ProvisionBundleCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "provision-bundle", abstract: "Write the shared Make rules and lint settings.")

  func run() throws {
    let root = FileManager.default.currentDirectoryPath + "/"
    let context = PathContext(pwd: root, cwd: root)
    guard LintResources.ensure(context: context) else { throw ExitCode.failure }
    guard let rules = LintResources.embedded("swift.mk"), !rules.isEmpty else {
      throw ValidationError("Reinstall swift-mk. The shared Make rules are missing.")
    }
    let file = URL(fileURLWithPath: root).appendingPathComponent(".make/swift.mk")
    try Text.writeIfChanged(rules, to: file)
  }
}
