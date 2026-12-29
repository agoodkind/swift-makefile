//
//  CICommand.swift
//  SwiftMkCLI
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import ArgumentParser
import SwiftMkCore

// MARK: - CICommand

struct CICommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "ci",
    abstract: "Run GitHub Actions workflow steps.",
    subcommands: [
      DetectChanges.self, PlanRunner.self, WatchPoolQueue.self, CancelStrandedPoolJobs.self,
      BrewInstall.self, SigningCleanup.self, ResolveReleaseSource.self,
      RunVerify.self, FinalizeStages.self, PublishSkipped.self, ReleaseBuild.self,
      VerifyRelease.self,
    ])

  struct DetectChanges: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Decide whether CI should run.")

    func run() throws {
      Output.debug("ci: detecting changes")
      try CIDetectChanges().run()
    }
  }

  struct PlanRunner: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Select the runner and signing settings.")

    func run() throws {
      Output.debug("ci: selecting a runner")
      try CIRunnerPlan().run()
    }
  }

  struct WatchPoolQueue: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Cancel the run if a pool job waits too long.")

    @Option(help: "Runner label to watch.") var poolLabel: String
    @Option(help: "Maximum time a job can wait in the queue.") var timeoutSeconds: Int

    func run() throws {
      Output.debug("ci: watching the pool queue for \(timeoutSeconds) seconds")
      try CIWatchQueue().run(poolLabel: poolLabel, timeoutSeconds: timeoutSeconds)
    }
  }

  struct CancelStrandedPoolJobs: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Cancel active or queued runs with a stranded pool job.")

    @Option(help: "Self-hosted pool runner label.") var poolLabel: String
    @Option(help: "Seconds a queued pool job may wait before cancellation.")
    var stuckThresholdSeconds: Int

    func run() throws {
      Output.debug(
        "ci: scanning for \(poolLabel) jobs queued at least \(stuckThresholdSeconds) seconds")
      try CICancelStrandedPoolJobs().run(
        poolLabel: poolLabel, stuckThresholdSeconds: stuckThresholdSeconds)
    }
  }

  struct BrewInstall: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Install Homebrew packages.")

    @Flag(help: "Refresh Homebrew unless the pool refreshed it at boot.") var update = false
    @Argument(help: "Packages to install.") var packages: [String] = []

    func run() throws {
      Output.debug("ci: preparing \(packages.count) Homebrew packages")
      try CIBrew().run(update: update, packages: packages)
    }
  }

  struct SigningCleanup: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Delete the temporary signing keychain and restore the search list.")

    @Option(help: "Temporary signing keychain path.") var keychain: String
    @Option(help: "Search list file from signing-import.") var searchList: String

    func run() throws {
      #if os(macOS)
        try SigningKeychain.cleanup(keychain: keychain, searchList: searchList)
      #else
        throw ValidationError("Run signing-cleanup on macOS.")
      #endif
    }
  }

  struct ResolveReleaseSource: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Select the release track, source commit, and stable tag.")

    func run() throws {
      Output.debug("ci: selecting the release source")
      try CIReleaseSource().run()
    }
  }

  struct RunVerify: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Run the project verification stages.")

    func run() throws {
      Output.debug("ci: starting verification")
      try CIVerify().run()
    }
  }

  struct FinalizeStages: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Report unfinished verification stages.")

    func run() throws { try CIVerify().finalize() }
  }

  struct PublishSkipped: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Report all four stages as skipped.")

    func run() throws { try CIVerify().publishSkipped() }
  }

  struct ReleaseBuild: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Build and checksum release artifacts.")

    func run() throws { try CIRelease().build() }
  }

  struct VerifyRelease: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check the published release asset.")

    func run() throws { try CIRelease().verify() }
  }
}
