//
//  ToolchainSharedCacheTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-07-07.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - ToolchainSharedCacheTests

/// Env-driven, so serialized to keep the process-global cache vars from racing.
@Suite(.serialized)
enum ToolchainSharedCacheTests {
  @Test
  static func buildSharesModuleCacheSpmCloneAndCasAcrossWorktrees() {
    withSharedCacheEnv(
      module: "/tmp/swift-mk-mc",
      spm: "/tmp/swift-mk-spm",
      cas: "/tmp/swift-mk-cas"
    ) {
      let request = Toolchain.Request(
        generator: .tuist,
        scheme: "App",
        workspace: "App.xcworkspace",
        derivedDataPath: ".derived-data"
      )
      let args = Toolchain.xcodebuildArguments(request, actions: ["build"])
      // DerivedData stays per worktree; only the content-addressed caches are shared.
      #expect(args.contains("-derivedDataPath"))
      #expect(args.contains(".derived-data"))
      #expect(args.contains("-clonedSourcePackagesDirPath"))
      #expect(args.contains("/tmp/swift-mk-spm"))
      #expect(args.contains("MODULE_CACHE_DIR=/tmp/swift-mk-mc"))
      // The CAS store is pinned outside DerivedData so the dead-code `rm` cannot wipe it.
      #expect(args.contains("COMPILATION_CACHE_CAS_PATH=/tmp/swift-mk-cas"))
      #expect(args.last == "build")
    }
  }

  @Test
  static func sharedCachesOmittedWhenDisabled() {
    withSharedCacheEnv(module: "off", spm: "none", cas: "off") {
      #expect(Toolchain.sharedCacheArguments().isEmpty)
    }
  }

  @Test
  static func sharedCachesFallBackToLibraryCachesWhenUnset() {
    withSharedCacheEnv(module: nil, spm: nil, cas: nil) {
      let joined = Toolchain.sharedCacheArguments().joined(separator: " ")
      #expect(joined.contains("Library/Caches/swift-mk/ModuleCache"))
      #expect(joined.contains("Library/Caches/swift-mk/SourcePackages"))
      #expect(joined.contains("Library/Caches/swift-mk/CompilationCache"))
    }
  }

  @Test
  static func sharedSourcePackagesPopulationProbeUsesEnumerator() throws {
    let source = try rootFile("Sources/SwiftMkCore/Toolchain.swift")

    #expect(source.contains("private static func sharedSourcePackagesCheckoutIsPopulated"))
    #expect(source.contains("FileManager.default.enumerator(atPath: checkoutsURL.path)"))
    #expect(source.contains("return enumerator.nextObject() != nil"))
    #expect(!source.contains("contentsOfDirectory(atPath: checkoutsURL.path)"))
  }

  @Test
  static func sharedSourcePackagesCheckoutPopulationGatesPoolResolution() throws {
    try withTemporaryDirectory { directory in
      let checkouts = directory.appendingPathComponent("checkouts", isDirectory: true)

      withSharedCacheEnv(module: "off", spm: directory.path, cas: "off", pool: "1") {
        #expect(!Toolchain.sharedCacheArguments().contains("-disableAutomaticPackageResolution"))
      }

      try FileManager.default.createDirectory(
        at: checkouts, withIntermediateDirectories: true)
      withSharedCacheEnv(module: "off", spm: directory.path, cas: "off", pool: "1") {
        #expect(!Toolchain.sharedCacheArguments().contains("-disableAutomaticPackageResolution"))
      }

      let checkout = checkouts.appendingPathComponent("dependency")
      try "dependency\n".write(to: checkout, atomically: true, encoding: .utf8)
      withSharedCacheEnv(module: "off", spm: directory.path, cas: "off", pool: "1") {
        #expect(Toolchain.sharedCacheArguments().contains("-disableAutomaticPackageResolution"))
      }
    }
  }

  @Test
  static func xcodebuildInjectsCompilationCacheArgsUnlessExplicitlySet() {
    TestGlobalLock.withLock {
      let prior = currentEnv("SWIFT_MK_XCODEBUILD_ARGS")
      let priorRemoteCAS = currentEnv("SWIFT_MK_CAS_REMOTE_SERVICE_PATH")
      setenv(
        "SWIFT_MK_XCODEBUILD_ARGS",
        "COMPILATION_CACHE_ENABLE_CACHING=YES SWIFT_ENABLE_PREFIX_MAPPING=YES",
        1)
      unsetenv("SWIFT_MK_CAS_REMOTE_SERVICE_PATH")
      defer {
        setOrUnset("SWIFT_MK_XCODEBUILD_ARGS", prior)
        setOrUnset("SWIFT_MK_CAS_REMOTE_SERVICE_PATH", priorRemoteCAS)
      }

      let plain = Toolchain.Request(
        generator: .xcodegen,
        scheme: "Helper",
        project: "App.xcodeproj")
      let injected = Toolchain.xcodebuildArguments(plain, actions: ["build"])
      #expect(injected.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
      #expect(injected.contains("SWIFT_ENABLE_PREFIX_MAPPING=YES"))

      let disabled = Toolchain.Request(
        generator: .xcodegen,
        scheme: "Helper",
        project: "App.xcodeproj",
        extraArguments: ["COMPILATION_CACHE_ENABLE_CACHING=NO"])
      let preserved = Toolchain.xcodebuildArguments(disabled, actions: ["build"])
      #expect(preserved.contains("COMPILATION_CACHE_ENABLE_CACHING=NO"))
      #expect(!preserved.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
    }
  }

  private final class TestBundle {}

  @Test
  static func testCommandForwardsXcodeFlagsAfterTheSeparator() throws {
    let products = Bundle(for: TestBundle.self).bundleURL.deletingLastPathComponent()
    let engine = products.appendingPathComponent("swift-mk").path
    try withTemporaryDirectory { directory in
      try FileManager.default.createSymbolicLink(
        atPath: directory.appendingPathComponent("tuist").path, withDestinationPath: "/bin/echo")
      let cache = "COMPILATION_CACHE_ENABLE_CACHING=YES"
      let filter = "-only-testing:Suite/Case"
      let result = Shell.run(
        engine,
        ["toolchain", "test", "--scheme", "Example", "APP_NAME=Example", "--", filter],
        environment: ["PATH": directory.path + ":/usr/bin:/bin", "SWIFT_MK_XCODEBUILD_ARGS": cache])
      try #require(result.status == 0, "exit \(result.status): \(result.combined)")
      let arguments = result.stdout.split(whereSeparator: \.isWhitespace)
      let forwarded = arguments.drop { $0 != "--" }.dropFirst()
      #expect(forwarded.contains(Substring(filter)))
      #expect(forwarded.contains("APP_NAME=Example"))
      #expect(forwarded.filter { $0 == cache }.count == 1)
    }
  }

  @Test
  static func xcodebuildInjectsRemoteCASSettingsWhenServicePathExists() throws {
    try withTemporaryDirectory { directory in
      let socketFile = directory.appendingPathComponent("cas.sock")
      try Data().write(to: socketFile)
      let missingSocket = directory.appendingPathComponent("missing.sock").path

      TestGlobalLock.withLock {
        let priorArgs = currentEnv("SWIFT_MK_XCODEBUILD_ARGS")
        let priorRemote = currentEnv("SWIFT_MK_CAS_REMOTE_SERVICE_PATH")
        unsetenv("SWIFT_MK_XCODEBUILD_ARGS")
        defer {
          setOrUnset("SWIFT_MK_XCODEBUILD_ARGS", priorArgs)
          setOrUnset("SWIFT_MK_CAS_REMOTE_SERVICE_PATH", priorRemote)
        }

        let plain = Toolchain.Request(
          generator: .xcodegen,
          scheme: "Helper",
          project: "App.xcodeproj")

        setenv("SWIFT_MK_CAS_REMOTE_SERVICE_PATH", socketFile.path, 1)
        let args = Toolchain.xcodebuildArguments(plain, actions: ["build"])
        #expect(args.contains("COMPILATION_CACHE_ENABLE_CACHING=YES"))
        #expect(args.contains("COMPILATION_CACHE_ENABLE_PLUGIN=YES"))
        #expect(args.contains("COMPILATION_CACHE_REMOTE_SERVICE_PATH=\(socketFile.path)"))

        let alreadyEnabled = Toolchain.Request(
          generator: .xcodegen,
          scheme: "Helper",
          project: "App.xcodeproj",
          extraArguments: ["COMPILATION_CACHE_ENABLE_CACHING=YES"])
        let enabledArgs = Toolchain.xcodebuildArguments(alreadyEnabled, actions: ["build"])
        let cachingCount = enabledArgs.filter { $0 == "COMPILATION_CACHE_ENABLE_CACHING=YES" }.count
        #expect(cachingCount == 1)
        #expect(enabledArgs.contains("COMPILATION_CACHE_ENABLE_PLUGIN=YES"))
        #expect(enabledArgs.contains("COMPILATION_CACHE_REMOTE_SERVICE_PATH=\(socketFile.path)"))

        let disabled = Toolchain.Request(
          generator: .xcodegen,
          scheme: "Helper",
          project: "App.xcodeproj",
          extraArguments: ["COMPILATION_CACHE_ENABLE_CACHING=NO"])
        let disabledArgs = Toolchain.xcodebuildArguments(disabled, actions: ["build"])
        #expect(!disabledArgs.contains("COMPILATION_CACHE_ENABLE_PLUGIN=YES"))
        #expect(!disabledArgs.contains("COMPILATION_CACHE_REMOTE_SERVICE_PATH=\(socketFile.path)"))

        setenv("SWIFT_MK_CAS_REMOTE_SERVICE_PATH", missingSocket, 1)
        let missingArgs = Toolchain.xcodebuildArguments(plain, actions: ["build"])
        #expect(!missingArgs.contains("COMPILATION_CACHE_ENABLE_PLUGIN=YES"))
        #expect(!missingArgs.contains("COMPILATION_CACHE_REMOTE_SERVICE_PATH=\(missingSocket)"))
      }
    }
  }

  @Test
  static func tuistInstallSkipsWhenStampMatchesAndInvalidatesOnChange() throws {
    try withTemporaryDirectory { directory in
      let tuistDir = directory.appendingPathComponent("Tuist", isDirectory: true)
      let buildDir = tuistDir.appendingPathComponent(".build", isDirectory: true)
      try FileManager.default.createDirectory(at: buildDir, withIntermediateDirectories: true)
      let manifest = tuistDir.appendingPathComponent("Package.swift")
      let resolved = tuistDir.appendingPathComponent("Package.resolved")
      try "// manifest\n".write(to: manifest, atomically: true, encoding: .utf8)
      try "{\"pins\":[]}\n".write(to: resolved, atomically: true, encoding: .utf8)
      try "ok\n".write(
        to: buildDir.appendingPathComponent("marker"), atomically: true, encoding: .utf8)

      let initialStamp = try #require(
        Toolchain.tuistInstallStamp(in: directory.path, tuistVersion: "4.100.0"))
      let stampURL = directory.appendingPathComponent(Toolchain.tuistInstallStampRelativePath)
      try initialStamp.write(to: stampURL, atomically: true, encoding: .utf8)

      #expect(Toolchain.tuistBuildPopulated(in: directory.path))
      #expect(Toolchain.installTuistDependencies(in: directory.path, tuistVersion: "4.100.0") == 0)

      try "{\"pins\":[{\"identity\":\"x\"}]}\n".write(
        to: resolved, atomically: true, encoding: .utf8)
      let updatedStamp = try #require(
        Toolchain.tuistInstallStamp(in: directory.path, tuistVersion: "4.100.0"))
      #expect(updatedStamp != initialStamp)
    }
  }

  @Test
  static func withSharedCacheEnvRestoresLiveEnvironmentValues() {
    TestGlobalLock.withLock {
      let savedModule = currentEnv("SWIFT_MK_MODULE_CACHE")
      let savedSpm = currentEnv("SWIFT_MK_SPM_CACHE")
      let savedCas = currentEnv("SWIFT_MK_XCODE_CACHE_PATH")
      let savedPool = currentEnv("SWIFT_MK_POOL")
      _ = ProcessInfo.processInfo.environment
      setOrUnset("SWIFT_MK_MODULE_CACHE", "/tmp/live-module")
      setOrUnset("SWIFT_MK_SPM_CACHE", "/tmp/live-spm")
      setOrUnset("SWIFT_MK_XCODE_CACHE_PATH", "/tmp/live-cas")
      setOrUnset("SWIFT_MK_POOL", "1")
      defer {
        setOrUnset("SWIFT_MK_MODULE_CACHE", savedModule)
        setOrUnset("SWIFT_MK_SPM_CACHE", savedSpm)
        setOrUnset("SWIFT_MK_XCODE_CACHE_PATH", savedCas)
        setOrUnset("SWIFT_MK_POOL", savedPool)
      }

      withSharedCacheEnv(module: "off", spm: "none", cas: "off", pool: nil) {
        #expect(Toolchain.sharedCacheArguments().isEmpty)
      }

      #expect(currentEnv("SWIFT_MK_MODULE_CACHE") == "/tmp/live-module")
      #expect(currentEnv("SWIFT_MK_SPM_CACHE") == "/tmp/live-spm")
      #expect(currentEnv("SWIFT_MK_XCODE_CACHE_PATH") == "/tmp/live-cas")
      #expect(currentEnv("SWIFT_MK_POOL") == "1")
    }
  }

  // Serialize on the shared process-wide lock so a suite reading SWIFT_MK_POOL live
  // (ToolchainTuistCacheTests) never observes this suite's env mutations mid-read.
  private static func withSharedCacheEnv(
    module: String?, spm: String?, cas: String?, pool: String? = nil, _ run: () -> Void
  ) {
    TestGlobalLock.withLock {
      let priorModule = currentEnv("SWIFT_MK_MODULE_CACHE")
      let priorSpm = currentEnv("SWIFT_MK_SPM_CACHE")
      let priorCas = currentEnv("SWIFT_MK_XCODE_CACHE_PATH")
      let priorPool = currentEnv("SWIFT_MK_POOL")
      setOrUnset("SWIFT_MK_MODULE_CACHE", module)
      setOrUnset("SWIFT_MK_SPM_CACHE", spm)
      setOrUnset("SWIFT_MK_XCODE_CACHE_PATH", cas)
      setOrUnset("SWIFT_MK_POOL", pool)
      defer {
        setOrUnset("SWIFT_MK_MODULE_CACHE", priorModule)
        setOrUnset("SWIFT_MK_SPM_CACHE", priorSpm)
        setOrUnset("SWIFT_MK_XCODE_CACHE_PATH", priorCas)
        setOrUnset("SWIFT_MK_POOL", priorPool)
      }
      run()
    }
  }

  private static func currentEnv(_ name: String) -> String? {
    guard let raw = getenv(name) else { return nil }
    return String(cString: raw)
  }

  private static func setOrUnset(_ name: String, _ value: String?) {
    if let value {
      setenv(name, value, 1)
    } else {
      unsetenv(name)
    }
  }

  private static func rootFile(_ relativePath: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    return try String(
      contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
  }

  private static func withTemporaryDirectory(_ run: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swift-mk-shared-cache-\(UUID().uuidString)",
      isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
      removeTemporaryDirectory(directory)
    }
    try run(directory)
  }

  private static func removeTemporaryDirectory(_ directory: URL) {
    let removalResult = Result {
      try FileManager.default.removeItem(at: directory)
    }
    if case .failure(let error) = removalResult {
      Issue.record("could not remove temporary directory \(directory.path): \(error)")
    }
  }
}
