//
//  BootstrapCIRunReuseTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-12.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

@Test
func helperReusesSnapshotWithinSameCIRun() async throws {
  try await FetchServer.withServer(files: engineFiles()) { server in
    let directory = try temporaryConsumer()
    let environment = [
      "SWIFT_MK_CODELOAD_BASE": server.codeloadBase,
      "GITHUB_ACTIONS": "true",
      "GITHUB_RUN_ID": "42",
    ]

    let first = await runHelper(directory: directory, environment: environment)
    #expect(first.status == 0, "\(first.stderr)")
    #expect(server.requests().count == 1)

    let second = await runHelper(directory: directory, environment: environment)
    #expect(second.status == 0, "\(second.stderr)")
    #expect(server.requests().count == 1)
  }
}
