//
//  BuildCacheTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - BuildCacheTests

enum BuildCacheTests {
  @Test(arguments: ["none", " OFF ", "0", "foo"])
  static func skipsUnavailableSelections(_ name: String) {
    #expect(BuildCache.resolve(selection: name) { _ in "/usr/bin/ccache" } == nil)
  }

  @Test
  static func prefersCcacheWhenBothAreInstalled() throws {
    let cache = try #require(BuildCache.resolve(selection: "") { "/opt/bin/\($0)" })
    #expect(cache.statisticsArguments == ["-s"])
  }

  @Test(arguments: ["ccache", "sccache"])
  static func refreshesOnlyStaleCompilerLinks(_ tool: String) throws {
    let cache = BuildCache(path: "/opt/bin/\(tool)")
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent("cache test \(UUID())")
    defer {
      do { try manager.removeItem(at: folder) } catch { Issue.record("Cleanup failed: \(error)") }
    }
    let old = BuildCache(path: "/usr/local/bin/\(tool)")
    let variables = try old.swiftPMEnvironment(in: folder)
    let refreshed = try cache.swiftPMEnvironment(in: folder)
    #expect(refreshed == variables)
    #expect(try cache.swiftPMEnvironment(in: folder) == refreshed)
    for (key, executable) in [("CC", "clang"), ("CXX", "clang++")] {
      let path = try #require(variables[key])
      #expect(URL(fileURLWithPath: path).lastPathComponent == executable)
      #expect(try manager.destinationOfSymbolicLink(atPath: path) == cache.path)
    }
    let file = try #require(variables["CC"])
    try manager.removeItem(atPath: file)
    try "keep".write(toFile: file, atomically: true, encoding: .utf8)
    #expect(throws: (any Error).self) { try cache.swiftPMEnvironment(in: folder) }
    #expect(try String(contentsOfFile: file, encoding: .utf8) == "keep")
  }

  @Test(arguments: ["", " sccache\n"])
  static func selectsSccache(_ name: String) throws {
    let cache = BuildCache.resolve(selection: name) { tool in
      tool == "sccache" ? "/opt/bin/sccache" : nil
    }
    #expect(cache?.path == "/opt/bin/sccache")
    #expect(cache?.statisticsArguments == ["--show-stats"])
  }

  @Test(arguments: ["", "ccache"])
  static func skipsMissingTools(_ name: String) {
    #expect(BuildCache.resolve(selection: name) { _ in nil } == nil)
  }

  @Test
  static func ccacheEnvironmentSetsPortableBaseDirAndNoHashDir() {
    let cache = BuildCache(path: "/opt/homebrew/bin/ccache")
    let env = cache.environment
    #expect(env["CCACHE_BASEDIR"] == FileManager.default.currentDirectoryPath)
    #expect(env["CCACHE_NOHASHDIR"] == "1")
    #expect(env["CCACHE_DEPEND"] == "1")
    #expect(env["CCACHE_SLOPPINESS"] == "modules")
  }
}
