//
//  LinuxEngineCacheTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - LinuxEngineCacheTests

enum LinuxEngineCacheTests {}

@Test
func linuxEngineRestoresBuildFilesOnlyForMissingAssets() async throws {
  let home = try temporaryConsumer()
  defer { removeIfPresent(home) }
  let root = BootstrapHelperRunner.repositoryRoot()
  let fixture = root + "/Tests/SwiftMkCoreTests/Fixtures/linux-engine-cache.sh"
  let result = await OffPoolWork.run {
    Shell.run("/bin/bash", [fixture, root, home])
  }
  #expect(result.status == 0, "\(result.combined)")
}
