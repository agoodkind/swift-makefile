//
//  CIRelease.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// MARK: - CIRelease

package struct CIRelease {
  private typealias Failure = CIWorkflowSupport.Failure

  private static let manifestName = "checksums.txt"
  private static let verificationAttempts = 5
  private static let retryInterval: TimeInterval = 15
  private let workflow: CIWorkflowSupport
  private let digest: (URL) throws -> String

  package init() { self.init(workflow: CIWorkflowSupport()) }

  init(workflow: CIWorkflowSupport) {
    self.init(workflow: workflow) { file in
      try Self.sha256(file: file, workflow: workflow)
    }
  }

  init(workflow: CIWorkflowSupport, digest: @escaping (URL) throws -> String) {
    self.workflow = workflow
    self.digest = digest
  }

  package func build() throws {
    let path = try workflow.require("SWIFT_MK_DIST_DIR")
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    let target = workflow.value("BUILD_TARGET") ?? "release-build"
    try workflow.make(target: target, release: true)
    let files = try artifacts(in: directory)
    let manifest = directory.appendingPathComponent(Self.manifestName)
    let assets = try checksumAssets(manifest: manifest, files: files)
    if workflow.value("NOTARIZE") == "true" {
      try notarize(files)
    }
    // Stapling changes the artifact bytes. Preserve the release manifest order.
    let content = try checksums(for: assets)
    Output.debug("ci: writing checksums for \(assets.count) release artifacts")
    try content.write(to: manifest, atomically: true, encoding: .utf8)
    let recorded = try String(contentsOf: manifest, encoding: .utf8)
    guard try recorded == checksums(for: assets) else {
      throw Failure("Release artifacts do not match \(manifest.path).")
    }
  }

  private func artifacts(in directory: URL) throws -> [URL] {
    let entries = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    var files: [URL] = []
    for entry in entries {
      let attributes = try FileManager.default.attributesOfItem(atPath: entry.path)
      guard attributes[.type] as? FileAttributeType == .typeRegular else {
        throw Failure("Expected a regular release file at \(entry.path).")
      }
      let name = entry.lastPathComponent
      if name == Self.manifestName { continue }
      guard !name.contains(where: \.isNewline), !name.contains("\\") else {
        throw Failure("Remove newlines and backslashes from release filenames.")
      }
      files.append(entry)
    }
    guard !files.isEmpty else {
      throw Failure("Build release artifacts in \(directory.path).")
    }
    return files.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  private func checksumAssets(manifest: URL, files: [URL]) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: manifest.path) else { return files }
    let text = try String(contentsOf: manifest, encoding: .utf8)
    var assets: [URL] = []
    var seen: Set<String> = []
    for line in text.split(whereSeparator: \.isNewline) {
      guard let match = line.wholeMatch(of: /[a-fA-F0-9]{64} [ *](.+)/) else {
        throw Failure("Correct the malformed checksum in \(manifest.path).")
      }
      let name = String(match.1)
      guard let asset = files.first(where: { $0.lastPathComponent == name }) else {
        throw Failure("Missing release artifact \(name) from \(manifest.path).")
      }
      guard seen.insert(name).inserted else {
        throw Failure("Remove the duplicate entry for \(name) in \(manifest.path).")
      }
      assets.append(asset)
    }
    guard !assets.isEmpty else { throw Failure("List release artifacts in \(manifest.path).") }
    return assets
  }

  private func notarize(_ files: [URL]) throws {
    let engine = try workflow.require("SWIFT_MK_BIN")
    let patterns = Env.words(try workflow.require("NOTARIZE_PATTERN"))
    let matches = files.filter { file in
      patterns.contains { fnmatch($0, file.lastPathComponent, 0) == 0 }
    }
    guard !matches.isEmpty else {
      throw Failure("NOTARIZE_PATTERN did not match any release artifacts.")
    }
    Output.debug("ci: notarizing \(matches.count) release artifacts")
    try workflow.run(engine, ["notarize"] + matches.map(\.path), stream: true)
  }

  private func checksums(for files: [URL]) throws -> String {
    var content = ""
    for file in files {
      let checksum = try digest(file)
      guard checksum.wholeMatch(of: /[a-f0-9]{64}/) != nil else {
        throw Failure("Cannot read a SHA-256 checksum for \(file.path).")
      }
      content += "\(checksum)  \(file.lastPathComponent)\n"
    }
    return content
  }

  private static func sha256(file: URL, workflow: CIWorkflowSupport) throws -> String {
    Output.debug("ci: computing the SHA-256 checksum of \(file.lastPathComponent)")
    #if canImport(CryptoKit)
      let handle = try FileHandle(forReadingFrom: file)
      defer {
        do {
          try handle.close()
        } catch {
          Output.warning("ci: cannot close \(file.path): \(error)")
        }
      }
      var hasher = SHA256()
      while let chunk = try handle.read(upToCount: SourceDigest.fileDigestChunkBytes),
        !chunk.isEmpty
      {
        hasher.update(data: chunk)
      }
      return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    #else
      let output = try workflow.run("shasum", ["-a", "256", "--", file.path])
      guard let checksum = output.split(separator: " ").first else {
        throw Failure("shasum did not return a checksum for \(file.path).")
      }
      return String(checksum)
    #endif
  }

  package func verify() throws {
    let engine = try workflow.require("SWIFT_MK_BIN")
    let repository = try workflow.require("RELEASE_REPO")
    let tag = try workflow.require("RELEASE_TAG")
    let template = try workflow.require("RELEASE_ASSET_TEMPLATE")
    let version = try workflow.require("ARTIFACT_VERSION")
    let asset = template.replacingOccurrences(of: "__ARTIFACT_VERSION__", with: version)
    var arguments = ["verify-release", "--repo", repository, "--tag", tag, "--asset", asset]
    if let binary = workflow.value("RELEASE_BINARY") {
      arguments += ["--binary", binary]
    }
    let signed = workflow.value("REQUIRE_SIGNATURE") != "false"
    if let team = workflow.value("RELEASE_TEAM_ID") {
      arguments += ["--team-id", team]
    } else if signed {
      throw Failure("Set RELEASE_TEAM_ID for signature verification.")
    }
    arguments.append(signed ? "--require-signature" : "--no-require-signature")
    for attempt in 1...Self.verificationAttempts {
      Output.debug("ci: verifying \(asset) for \(tag), attempt \(attempt)")
      do {
        try workflow.run(engine, arguments, stream: true)
        return
      } catch {
        guard attempt < Self.verificationAttempts else { throw error }
        workflow.sleep(Self.retryInterval)
      }
    }
  }
}
