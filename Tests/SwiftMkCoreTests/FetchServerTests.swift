//
//  FetchServerTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-07-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import SwiftMkCore
import Testing

// MARK: - FetchServerTests

enum FetchServerTests {}

@Test
func fetchServerServesTarballAndHonorsIfNoneMatch() async throws {
  try await FetchServer.withServer(files: ["swift.mk": "SWIFT_MK := 1\n"]) { server in
    let url = try #require(
      URL(string: server.codeloadBase + "/agoodkind/swift-makefile/tar.gz/main"))
    let (firstBody, firstResponse) = try await URLSession.shared.data(from: url)
    let firstHTTP = try #require(firstResponse as? HTTPURLResponse)
    #expect(firstHTTP.statusCode == 200)
    #expect(!firstBody.isEmpty)

    let etag = try #require(firstHTTP.value(forHTTPHeaderField: "ETag"))

    var conditional = URLRequest(url: url)
    conditional.setValue(etag, forHTTPHeaderField: "If-None-Match")
    conditional.cachePolicy = .reloadIgnoringLocalCacheData
    let (_, secondResponse) = try await URLSession.shared.data(for: conditional)
    #expect((secondResponse as? HTTPURLResponse)?.statusCode == 304)

    await server.setFiles(["swift.mk": "SWIFT_MK := 2\n"])
    let (_, thirdResponse) = try await URLSession.shared.data(for: conditional)
    #expect((thirdResponse as? HTTPURLResponse)?.statusCode == 200)

    #expect(server.requests().count == 3)
  }
}

@Test
func fetchServerArchiveExtractsWithSystemTar() async throws {
  let files = [
    "swift.mk": "# swift.mk v1\n",
    "Resources/help.txt": "Build and test\n",
  ]
  try await FetchServer.withServer(files: files) { server in
    let manager = FileManager.default
    let workDirectory = manager.temporaryDirectory.appendingPathComponent(
      "fetch-extract-" + UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    defer { removeIfPresent(workDirectory.path) }

    let archive = workDirectory.appendingPathComponent("snapshot.tar.gz")
    let url = try #require(
      URL(string: server.codeloadBase + "/agoodkind/swift-makefile/tar.gz/main"))
    let (body, _) = try await URLSession.shared.data(from: url)
    try body.write(to: archive)

    let target = workDirectory.appendingPathComponent("tree", isDirectory: true)
    try manager.createDirectory(at: target, withIntermediateDirectories: true)
    let result = await OffPoolWork.run {
      Shell.run("tar", ["-xzf", archive.path, "-C", target.path, "--strip-components", "1"])
    }
    try #require(result.status == 0, "tar exited \(result.status): \(result.combined)")

    let extracted = try String(
      contentsOf: target.appendingPathComponent("swift.mk"), encoding: .utf8)
    #expect(extracted == "# swift.mk v1\n")
    #expect(
      manager.fileExists(atPath: target.appendingPathComponent("Resources/help.txt").path))
  }
}

@Test
func fetchServerRecordsThePathAndCanForceAnErrorStatus() async throws {
  try await FetchServer.withServer(files: ["swift.mk": "SWIFT_MK := 1\n"]) { server in
    let url = try #require(
      URL(string: server.codeloadBase + "/agoodkind/swift-makefile/tar.gz/main"))

    server.forceStatus(404)
    let (firstBody, firstResponse) = try await URLSession.shared.data(from: url)
    #expect((firstResponse as? HTTPURLResponse)?.statusCode == 404)
    #expect(firstBody.isEmpty)

    server.forceStatus(500)
    let (secondBody, secondResponse) = try await URLSession.shared.data(from: url)
    #expect((secondResponse as? HTTPURLResponse)?.statusCode == 500)
    #expect(secondBody.isEmpty)

    let requests = server.requests()
    #expect(requests.map(\.status) == [404, 500])
    #expect(requests.allSatisfy { $0.path == "/agoodkind/swift-makefile/tar.gz/main" })
  }
}

@Test
func fetchServerCanOmitTheETagHeader() async throws {
  try await FetchServer.withServer(files: ["swift.mk": "SWIFT_MK := 1\n"]) { server in
    server.setETagEnabled(false)

    let url = try #require(
      URL(string: server.codeloadBase + "/agoodkind/swift-makefile/tar.gz/main"))
    let (_, response) = try await URLSession.shared.data(from: url)
    let http = try #require(response as? HTTPURLResponse)
    #expect(http.statusCode == 200)
    #expect(http.value(forHTTPHeaderField: "ETag") == nil)
  }
}
