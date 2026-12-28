//
//  CompileReportTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-20.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

struct CompileReportTests {
  @Test
  func countsCompilerDecisionsAcrossChunks() {
    var report = CompileReport()
    let message = Data("warning: keep this diagnostic\n".utf8)
    let first = Data("<unknown>:0: remark: cache hit for input ".utf8)
    let rest = Data(
      """
      file 'Demo.swift': key 'llvmcas://abc'
      <unknown>:0: remark: replay output file 'Demo.o': id 'llvmcas://def'
      remark: compile job cache miss for 'llvmcas://abc' [-Rcompile-job-cache-miss]

      """.utf8)
    #expect(report.process(first, verbose: false).isEmpty)
    #expect(report.process(rest + message, verbose: false) == message)
    #expect(report.hits == 1)
    #expect(report.misses == 1)
  }

  @Test
  func preservesVerboseOutputAndPartialLines() {
    var report = CompileReport()
    let lines = Data(
      """
      <unknown>:0: remark: cache miss for input file 'Demo.swift': key 'llvmcas://123'
      remark: compile job cache hit for 'llvmcas://def' [-Rcompile-job-cache-hit]
      failure
      """.utf8)
    let forwarded = report.process(lines, verbose: true)
    #expect(forwarded + report.finish() == lines)
    #expect(report.hits == 1)
    #expect(report.misses == 1)
  }

  @Test
  func countsRepeatedRemoteDiagnosticsOnce() {
    let encodedSize = 88
    let key = "0~" + String(repeating: "a", count: encodedSize)
    let line = Data(
      "<unknown>:0: remark: cache hit for input file 'Demo.swift': key '\(key)'\n".utf8)
    var report = CompileReport()
    #expect(report.process(line + line, verbose: false).isEmpty)
    #expect(report.hits == 1)
    #expect(report.keys == [key])
  }

  @Test
  func xcodeCountsReplayDecisionsAndPreservesBuildErrors() {
    let key = "0~" + String(repeating: "k", count: 88)
    var report = CompileReport()
    let start = Data("note: local cache miss for key: \(key)\nnote: replay ".utf8)
    let rest = Data(
      """
      cache hit
      note: using CAS output pcm: \(key)
      note: Replay cache miss (in target 'Library' from project 'App')
      Cache miss
      note: uploaded CAS output pcm: \(key)
      error: remote cache lookup failed
      note: 1 hit / 2 cacheable tasks (50%)

      """.utf8)
    #expect(report.process(start, verbose: false).isEmpty)
    let output = report.process(rest, verbose: false)
    #expect(
      output
        == Data("error: remote cache lookup failed\nnote: 1 hit / 2 cacheable tasks (50%)\n".utf8))
    #expect(report.keys == [key])
    #expect(report.hits == 1)
    #expect(report.misses == 1)
    #expect(report.metrics?.hits == 1)
    #expect(report.metrics?.misses == 1)
  }

  @Test(arguments: [true, false])
  func xcodeControlsRemarksIndependentlyOfSwiftPM(_ verbose: Bool) throws {
    let activity = try #require(
      CompilerActivity(
        executable: "xcodebuild",
        arguments: ["COMPILATION_CACHE_ENABLE_CACHING=YES", "build"],
        environment: [
          "SWIFT_MK_XCODE_CACHE_DIAGNOSTICS": String(verbose),
          "SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS": String(!verbose),
        ]))
    let line = Data("note: replay cache hit\n".utf8)
    #expect(activity.output(line) == (verbose ? line : Data()))
    #expect(
      activity.errors(Data("error: build failed\n".utf8)) == Data("error: build failed\n".utf8))
  }

  @Test
  func sendsOnlyRepositoryNames() {
    #expect(CompilerActivity.repository(from: "git@github.com:Owner/Repo.git") == "owner/repo")
    #expect(CompilerActivity.repository(from: "https://github.com/Owner/Repo") == "owner/repo")
    #expect(CompilerActivity.repository(from: "/private/local/path") == nil)
    #expect(CompilerActivity.repository(from: "https://example.org/owner/repo") == nil)
  }
}
