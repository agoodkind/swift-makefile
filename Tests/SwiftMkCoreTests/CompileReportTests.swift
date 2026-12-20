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
  func sendsOnlyRepositoryNames() {
    #expect(CompilerActivity.repository(from: "git@github.com:Owner/Repo.git") == "owner/repo")
    #expect(CompilerActivity.repository(from: "https://github.com/Owner/Repo") == "owner/repo")
    #expect(CompilerActivity.repository(from: "/private/local/path") == nil)
    #expect(CompilerActivity.repository(from: "https://example.org/owner/repo") == nil)
  }
}
