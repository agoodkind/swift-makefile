//
//  WaitForDownstackCommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-26.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import SwiftMkCore

// MARK: - WaitForDownstackCommand

struct WaitForDownstackCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "wait-for-downstack",
    abstract: "Wait for CI on the pull request below a stacked pull request."
  )

  func run() throws {
    Output.debug("wait-for-downstack")
    let status = DownstackWait.run()
    if status != 0 { throw ExitCode(status) }
  }
}
