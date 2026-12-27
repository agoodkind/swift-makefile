//
//  ReleaseEngineCITests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-06.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ReleaseEngineCITests

enum ReleaseEngineCITests {}

@Test
func installCiReleaseDownloadsAndVerifiesWithoutBuilding() async throws {
  let fixture = try await OffPoolWork.run { try EngineDmgFixture.make() }
  defer { removeIfPresent(fixture.directory) }

  try await FetchServer.withServer(files: engineFiles()) { server in
    let paths = ReleasePaths(repository: engineRepository)
    serveRelease(server, paths: paths, dmg: fixture.dmg, checksums: fixture.checksums)
    let directory = try temporaryConsumer()
    defer { removeIfPresent(directory) }
    let binPath = (directory as NSString).appendingPathComponent("toolchain/swift-mk")

    let first = await runCiReleaseCommand(
      subcommand: "install-ci-release",
      argument: "main",
      binPath: binPath,
      server: server)
    #expect(first.status == 0, "install-ci-release failed: \(first.stderr)")

    let second = await runCiReleaseCommand(
      subcommand: "install-ci-release",
      argument: "main",
      binPath: binPath,
      server: server)
    #expect(second.status == 0, "second install-ci-release failed: \(second.stderr)")

    let engineDownloads = server.requests().filter { $0.path == paths.engine }
    #expect(engineDownloads.count == 1)

    let requestCountBeforeVerify = server.requests().count
    let verified = await runCiReleaseCommand(
      subcommand: "verify-release-bin",
      argument: nil,
      binPath: binPath,
      server: server)
    #expect(verified.status == 0, "verify-release-bin failed: \(verified.stderr)")
    #expect(server.requests().count == requestCountBeforeVerify)

    let launched = await OffPoolWork.run {
      Shell.run(binPath, ["version"])
    }
    #expect(launched.stdout == "version: \(releaseTag)\n")
  }
}

@Test
func installCiReleaseRejectsLaggingMainAndBranchRefs() async throws {
  let fixture = try await OffPoolWork.run { try EngineDmgFixture.make() }
  defer { removeIfPresent(fixture.directory) }
  let gitDirectory = NSTemporaryDirectory() + "swift-mk-ci-release-git-" + UUID().uuidString
  defer { removeIfPresent(gitDirectory) }
  let commits = try await OffPoolWork.run { try makeTaggedGitRepo(at: gitDirectory) }

  try await FetchServer.withServer(files: engineFiles()) { server in
    let paths = ReleasePaths(repository: engineRepository)
    serveRelease(server, paths: paths, dmg: fixture.dmg, checksums: fixture.checksums)
    let directory = try temporaryConsumer()
    defer { removeIfPresent(directory) }
    let binPath = (directory as NSString).appendingPathComponent("toolchain/swift-mk")

    let lagging = await runCiReleaseCommand(
      subcommand: "install-ci-release",
      argument: "main",
      binPath: binPath,
      server: server,
      gitRemote: gitDirectory)
    #expect(lagging.status != 0)
    #expect(lagging.stderr.contains("does not match main"))
    #expect(!FileManager.default.fileExists(atPath: binPath))

    let featureBranch = await runCiReleaseCommand(
      subcommand: "install-ci-release",
      argument: "agoodkind/ci-speedup",
      binPath: binPath,
      server: server,
      gitRemote: gitDirectory)
    #expect(featureBranch.status != 0)
    #expect(!FileManager.default.fileExists(atPath: binPath))

    let pinnedTagSha = await runCiReleaseCommand(
      subcommand: "install-ci-release",
      argument: commits.taggedCommit,
      binPath: binPath,
      server: server,
      gitRemote: gitDirectory)
    #expect(pinnedTagSha.status == 0, "tagged sha failed: \(pinnedTagSha.stderr)")
    #expect(FileManager.default.isExecutableFile(atPath: binPath))
  }
}

private func runCiReleaseCommand(
  subcommand: String,
  argument: String?,
  binPath: String,
  server: FetchServer,
  gitRemote: String? = nil
) async -> Shell.Result {
  let script = BootstrapHelperRunner.repositoryRoot() + "/scripts/swift-mk-build.sh"
  var environment = [
    "SWIFT_MK_BIN": binPath,
    "SWIFT_MK_CACHE_ROOT": (binPath as NSString).deletingLastPathComponent,
    "SWIFT_MK_API_REPO": engineRepository,
    "SWIFT_MK_RELEASE_BASE": server.codeloadBase,
  ]
  if let gitRemote {
    environment["SWIFT_MK_GIT_REMOTE"] = gitRemote
  }
  var args = [script, subcommand]
  if let argument {
    args.append(argument)
  }
  let capturedArgs = args
  let capturedEnvironment = environment
  return await OffPoolWork.run {
    Shell.run("/bin/bash", capturedArgs, environment: capturedEnvironment)
  }
}

// MARK: - TaggedGitRepoCommits

private struct TaggedGitRepoCommits {
  let taggedCommit: String
}

/// Create a local repository with a release tag pointing to an earlier commit than main.
private func makeTaggedGitRepo(at directory: String) throws -> TaggedGitRepoCommits {
  try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
  let gitEnvironment = [
    "GIT_AUTHOR_NAME": "Test",
    "GIT_AUTHOR_EMAIL": "test@example.com",
    "GIT_COMMITTER_NAME": "Test",
    "GIT_COMMITTER_EMAIL": "test@example.com",
  ]
  func runGit(_ args: [String]) throws -> String {
    let result = Shell.run(
      "/usr/bin/git",
      ["-C", directory, "-c", "commit.gpgSign=false", "-c", "tag.gpgSign=false"] + args,
      environment: gitEnvironment)
    guard result.status == 0 else {
      throw ReleaseEngineFixtureError.hdiutilFailed(
        "git \(args.joined(separator: " ")): \(result.stderr)")
    }
    return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  _ = try runGit(["init", "-b", "main"])
  try "v1\n".write(
    toFile: (directory as NSString).appendingPathComponent("file.txt"),
    atomically: true,
    encoding: .utf8)
  _ = try runGit(["add", "file.txt"])
  _ = try runGit(["commit", "-m", "Initial commit"])
  let taggedCommit = try runGit(["rev-parse", "HEAD"])
  _ = try runGit(["tag", releaseTag])
  try "v2\n".write(
    toFile: (directory as NSString).appendingPathComponent("file.txt"),
    atomically: true,
    encoding: .utf8)
  _ = try runGit(["add", "file.txt"])
  _ = try runGit(["commit", "-m", "Ahead of release"])
  return TaggedGitRepoCommits(taggedCommit: taggedCommit)
}
