//
//  ReleaseEngineTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import CryptoKit
import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ReleaseEngineTests

enum ReleaseEngineTests {
  private static let tag = "26.12.27"
  private static let releases = "/agoodkind/swift-makefile/releases"
  private static let latest = releases + "/latest"
  private static let download = releases + "/download/" + tag + "/"
  private static let dmg = "swift-mk-engine_darwin_arm64.dmg"
  private static let archive = "swift-mk_linux_amd64.tar.gz"

  @Test
  static func diskImageInstallsTheCompiledEngineWithADifferentXcodePath() async throws {
    try await BootstrapHelperRunner.withConsumer { consumer in
      let selected = try await consumer.run("/usr/bin/xcode-select", ["-p"])
      try #require(selected.status == 0, "\(selected)")
      let developer = consumer.file("Alternate Xcode.app/Contents/Developer")
      try FileManager.default.createDirectory(
        at: developer.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        atPath: developer.path,
        withDestinationPath: selected.output.trimmingCharacters(in: .whitespacesAndNewlines))
      let source = consumer.file("image")
      try BootstrapHelperRunner.install(
        BootstrapTests.engine, at: source.appendingPathComponent("swift-mk"))
      let size = try BootstrapTests.engine.resourceValues(forKeys: [.fileSizeKey])
      let bytes = try #require(size.fileSize)
      let capacity = bytes / (1024 * 1024) + 32
      let image = consumer.file(dmg)
      let created = try await consumer.run(
        "/usr/bin/hdiutil",
        [
          "create", "-size", "\(capacity)m", "-srcfolder", source.path, "-volname", "swift-mk",
          "-format", "UDZO",
          image.path,
        ])
      try #require(created.status == 0, "\(created)")
      try serve(image, on: consumer.server)
      let installed = try await consumer.help(["DEVELOPER_DIR": developer.path])
      try #require(installed.status == 0, "\(installed)")
      #expect(installed.output.contains("make build"))
      let checked = try String(contentsOf: consumer.file("verified"), encoding: .utf8)
      #expect(checked == "stapler validate\ncodesign --verify\ncodesign -dvv\n")
      let link = try FileManager.default.destinationOfSymbolicLink(
        atPath: consumer.file(".make/libIndexStore.dylib").path)
      #expect(link.hasPrefix(developer.path + "/"))
      #expect(FileManager.default.fileExists(atPath: link))
      let files = try FileManager.default.contentsOfDirectory(atPath: consumer.file(".make").path)
      #expect(!files.contains { $0.hasSuffix(".bundle") })
      let requested = consumer.server.requests().map(\.path)
      #expect(
        requested == [
          BootstrapHelperRunner.raw, latest, download + "checksums.txt", download + dmg,
        ])
      try await checkInstalledLint(consumer)
    }
  }

  private static func checkInstalledLint(_ consumer: BootstrapHelperRunner) async throws {
    let initialized = try await consumer.run("/usr/bin/git", ["init"])
    try #require(initialized.status == 0, "\(initialized)")
    let path = consumer.file(".make/swiftlint.yml")
    try FileManager.default.removeItem(at: path)
    try "// MARK: - Sample\n\nstruct Sample {}\n".write(
      to: consumer.file("Sample.swift"), atomically: true, encoding: .utf8)
    let result = try await consumer.run(consumer.file(".make/swift-mk").path, ["lint-swiftlint"])
    #expect(result.status == 0, "\(result)")
    #expect(try !Data(contentsOf: path).isEmpty)
  }

  @Test
  static func concurrentLinuxInstallsShareOneDownloadAndReuseIt() async throws {
    try await BootstrapHelperRunner.withConsumer(linux: true) { consumer in
      try consumer.writeScript()
      try await serveLinux(consumer)
      redirect(consumer.server, to: tag + "///?source=latest#release")
      async let first = consumer.resolve()
      async let second = consumer.resolve()
      let results = try await [first, second]
      for result in results { try #require(result.status == 0, "\(result)") }
      let paths = consumer.server.requests().map(\.path)
      #expect(paths == [latest, download + "checksums.txt", download + archive])
      let marker = try String(
        contentsOf: consumer.file(".make/swift-mk.release-tag"), encoding: .utf8)
      #expect(marker == tag + "\n")
      let reused = try await consumer.resolve()
      #expect(reused.status == 0, "\(reused)")
      #expect(consumer.server.requests().count == paths.count)
    }
  }

  @Test
  static func latestReleaseRejectsChangedArchiveAndAnUnusableBinary() async throws {
    try await BootstrapHelperRunner.withConsumer(linux: true) { consumer in
      try consumer.writeScript()
      try await serveLinux(consumer)
      let path = download + archive
      let installed = consumer.file(".make/swift-mk")
      let previous = Data("existing engine".utf8)
      try previous.write(to: installed)
      consumer.server.setRoute(path, FetchRoute(status: 200, headers: [:], body: [0]))
      let wrong = try await consumer.resolve()
      #expect(wrong.status != 0)
      #expect(wrong.output.localizedCaseInsensitiveContains("checksum"), "\(wrong)")
      #expect(try Data(contentsOf: installed) == previous)

      try serve(consumer.file(archive), on: consumer.server)
      let failed = try await consumer.resolve(["FAIL_LAUNCH": "1"])
      #expect(failed.status != 0)
      #expect(failed.output.contains("37"), "\(failed)")
      #expect(failed.output.contains("could not start"), "\(failed)")
      #expect(try Data(contentsOf: installed) == previous)
      let valid = try await consumer.resolve()
      #expect(valid.status == 0, "\(valid)")
      #expect(consumer.server.requests().first?.path == latest)
    }
  }

  @Test
  static func lookupAndDownloadFailuresWarnBeforeReusingAWorkingEngine() async throws {
    try await BootstrapHelperRunner.withConsumer(linux: true) { consumer in
      try consumer.writeScript()
      try await serveLinux(consumer)
      let first = try await consumer.resolve()
      try #require(first.status == 0, "\(first)")
      let original = try Data(contentsOf: consumer.file(".make/swift-mk"))
      try FileManager.default.removeItem(at: consumer.file(".make/.swift-mk-release-checked"))
      let unavailable = FetchRoute(status: 503, headers: [:], body: [])
      consumer.server.setRoute(latest, unavailable)
      let lookup = try await consumer.resolve()
      #expect(lookup.status == 0, "\(lookup)")
      #expect(lookup.output.contains("503"), "\(lookup)")
      #expect(lookup.output.localizedCaseInsensitiveContains("warning"), "\(lookup)")

      let newer = tag + "-new"
      redirect(consumer.server, to: newer)
      consumer.server.setRoute(releases + "/download/" + newer + "/checksums.txt", unavailable)
      let request = try await consumer.resolve()
      #expect(request.status == 0, "\(request)")
      #expect(request.output.localizedCaseInsensitiveContains("warning"), "\(request)")
      #expect(request.output.contains(newer), "\(request)")
      #expect(try Data(contentsOf: consumer.file(".make/swift-mk")) == original)
      let failed = try await consumer.resolve(["FAIL_LAUNCH": "1"])
      #expect(failed.status != 0)
      #expect(failed.output.contains("could not start"), "\(failed)")
    }
  }

  private static func serveLinux(_ consumer: BootstrapHelperRunner) async throws {
    let executable = consumer.file("swift-mk")
    try BootstrapHelperRunner.install(
      BootstrapHelperRunner.repository.appendingPathComponent(
        "Tests/SwiftMkCoreTests/Fixtures/bootstrap-engine.sh"), at: executable)
    let created = try await consumer.run("/usr/bin/tar", ["-czf", archive, "swift-mk"])
    try #require(created.status == 0, "\(created)")
    try serve(consumer.file(archive), on: consumer.server)
  }

  private static func redirect(_ server: FetchServer, to release: String) {
    let location = server.codeloadBase + releases + "/tag/" + release
    server.setRoute(latest, FetchRoute(status: 302, headers: ["Location": location], body: []))
  }

  private static func serve(_ asset: URL, on server: FetchServer) throws {
    let data = try Data(contentsOf: asset)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let checksums = digest + "  " + asset.lastPathComponent + "\n"
    redirect(server, to: tag)
    server.setRoute(
      download + "checksums.txt", FetchRoute(status: 200, headers: [:], body: Array(checksums.utf8))
    )
    server.setRoute(
      download + asset.lastPathComponent, FetchRoute(status: 200, headers: [:], body: Array(data)))
  }
}
