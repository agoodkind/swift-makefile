//
//  SwiftPMTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - SwiftPMTests

/// Serialized because `cacheArgumentsWordSplit...` mutates the process environment.
@Suite(.serialized)
enum SwiftPMTests {
  @Test
  static func configurationArgumentsLowerTheXcodeName() {
    #expect(
      SwiftPM.configurationArguments(SwiftPM.Request(configuration: .debug)) == ["-c", "debug"])
    #expect(
      SwiftPM.configurationArguments(SwiftPM.Request(configuration: .release)) == ["-c", "release"])
  }

  @Test
  static func packageArgumentsOnlyWhenPathIsSet() {
    #expect(SwiftPM.packageArguments(SwiftPM.Request()).isEmpty)
    let withPath = SwiftPM.packageArguments(SwiftPM.Request(packagePath: "Tools"))
    #expect(withPath == ["--package-path", "Tools"])
  }

  @Test
  static func productArgumentsOnlyWhenProductIsSet() {
    #expect(SwiftPM.productArguments(SwiftPM.Request()).isEmpty)
    let withProduct = SwiftPM.productArguments(SwiftPM.Request(product: "CellTunnelDev"))
    #expect(withProduct == ["--product", "CellTunnelDev"])
  }

  @Test
  static func cacheArgumentsWordSplitTheEnvironmentFlags() {
    let priorPointer = getenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
    let prior = priorPointer.map { String(cString: $0) }
    // The compile cache may be on by default on a supporting toolchain, where
    // `make test` exports SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED=YES and
    // cacheArguments() would append the compile flags. Isolate the word-split behavior
    // by forcing the compile cache off regardless of the runner's toolchain.
    let priorEnabled = getenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED").map { String(cString: $0) }
    setenv("SWIFT_MK_SWIFTPM_CACHE_ARGS", "--enable-dependency-cache --manifest-cache shared", 1)
    setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", "NO", 1)
    defer {
      if let prior {
        setenv("SWIFT_MK_SWIFTPM_CACHE_ARGS", prior, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
      }
      if let priorEnabled {
        setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", priorEnabled, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED")
      }
    }
    #expect(
      SwiftPM.cacheArguments() == ["--enable-dependency-cache", "--manifest-cache", "shared"])
  }

  @Test
  static func compileCacheFlagsAppendedWhenEnabled() {
    let priorEnabled = getenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED").map { String(cString: $0) }
    let priorCxxEnabled = getenv("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED").map { pointer in
      String(cString: pointer)
    }
    let priorPath = getenv("SWIFT_MK_SWIFTPM_CACHE_PATH").map { String(cString: $0) }
    let priorDiag = getenv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS").map { String(cString: $0) }
    let priorArgs = getenv("SWIFT_MK_SWIFTPM_CACHE_ARGS").map { String(cString: $0) }
    let priorRemoteCAS = getenv("SWIFT_MK_CAS_REMOTE_SERVICE_PATH").map { String(cString: $0) }
    let priorRemoteToggle = getenv("SWIFT_MK_SWIFTPM_REMOTE_CAS").map { String(cString: $0) }
    setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", "YES", 1)
    setenv("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED", "NO", 1)
    setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", "/tmp/x", 1)
    unsetenv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS")
    unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
    unsetenv("SWIFT_MK_CAS_REMOTE_SERVICE_PATH")
    unsetenv("SWIFT_MK_SWIFTPM_REMOTE_CAS")
    defer {
      restoreEnv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", priorEnabled)
      restoreEnv("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED", priorCxxEnabled)
      restoreEnv("SWIFT_MK_SWIFTPM_CACHE_PATH", priorPath)
      restoreEnv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS", priorDiag)
      restoreEnv("SWIFT_MK_SWIFTPM_CACHE_ARGS", priorArgs)
      restoreEnv("SWIFT_MK_CAS_REMOTE_SERVICE_PATH", priorRemoteCAS)
      restoreEnv("SWIFT_MK_SWIFTPM_REMOTE_CAS", priorRemoteToggle)
    }
    let args = SwiftPM.cacheArguments()
    var expected = [
      "-Xswiftc", "-explicit-module-build",
      "-Xswiftc", "-cache-compile-job",
      "-Xswiftc", "-cas-path",
      "-Xswiftc", "/tmp/x",
    ]
    #if os(macOS)
      expected.append(contentsOf: [
        "-Xswiftc", "-scanner-prefix-map-sdk",
        "-Xswiftc", "/^sdk",
        "-Xswiftc", "-scanner-prefix-map-toolchain",
        "-Xswiftc", "/^toolchain",
      ])
      for mapping in SwiftPM.swiftPrefixMaps(packagePath: nil, environment: [:]) {
        if let eq = mapping.firstIndex(of: "=") {
          let oldPath = String(mapping[..<eq])
          let replacement = String(mapping[mapping.index(after: eq)...])
          expected.append(contentsOf: [
            "-Xswiftc", "-scanner-prefix-map-paths", "-Xswiftc", oldPath, "-Xswiftc", replacement,
          ])
        }
      }
    #endif
    expected.append(contentsOf: ["-Xswiftc", "-Rcache-compile-job", "--build-system", "native"])
    let suffix = Array(args.suffix(expected.count))
    #expect(suffix == expected, "expected compile-cache flags at end of \(args)")
    #expect(!args.contains("-Xcxx"), "C++ CAS flags must be absent when C++ cache is disabled")
  }

  @Test
  static func cxxCompileCacheFlagsAndPrefixMapsAppendedWhenEnabled() {
    let priorEnabled = getenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED").map { String(cString: $0) }
    let priorCxxEnabled = getenv("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED").map { pointer in
      String(cString: pointer)
    }
    let priorPath = getenv("SWIFT_MK_SWIFTPM_CACHE_PATH").map { String(cString: $0) }
    let priorDiag = getenv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS").map { String(cString: $0) }
    let priorArgs = getenv("SWIFT_MK_SWIFTPM_CACHE_ARGS").map { String(cString: $0) }
    let priorMaps = getenv("SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS").map { String(cString: $0) }
    setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", "YES", 1)
    setenv("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED", "YES", 1)
    setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", "/tmp/x", 1)
    setenv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS", "1", 1)
    unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
    unsetenv("SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS")
    defer {
      restoreEnv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", priorEnabled)
      restoreEnv("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED", priorCxxEnabled)
      restoreEnv("SWIFT_MK_SWIFTPM_CACHE_PATH", priorPath)
      restoreEnv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS", priorDiag)
      restoreEnv("SWIFT_MK_SWIFTPM_CACHE_ARGS", priorArgs)
      restoreEnv("SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS", priorMaps)
    }
    let request = SwiftPM.Request(
      packagePath: "/var/work/pkg",
      environment: [
        "HOME": "/var/home/runner",
        "SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS": "/var/work/pkg/sub=/^sub",
      ])
    let args = SwiftPM.cacheArguments(for: request)
    #expect(args.contains("-fdepscan=inline"))
    #if os(macOS)
      #expect(args.contains("-fdepscan-prefix-map-sdk=/^sdk"))
      #expect(args.contains("-fdepscan-prefix-map-toolchain=/^toolchain"))
      #expect(args.contains("-scanner-prefix-map-paths"))
      #expect(args.contains("/^sub"))
      #expect(args.contains("/^build"))
      #expect(args.contains("/^caches"))
      #expect(
        !args.contains("/^src"),
        "Swift prefix maps must not rewrite package root #filePath")
      #expect(
        !args.contains("/^home"),
        "Swift prefix maps must not rewrite HOME checkout #filePath")
    #else
      #expect(!args.contains("-fdepscan-prefix-map-sdk=/^sdk"))
      #expect(!args.contains("-fdepscan-prefix-map-toolchain=/^toolchain"))
    #endif
    #expect(args.contains("-fcache-compile-job"))
    #expect(args.contains("-fcas-path"))
    #expect(args.contains("-Rcompile-job-cache"))

    let customIndex = args.firstIndex(of: "-fdepscan-prefix-map=/var/work/pkg/sub=/^sub")
    let rootIndex = args.firstIndex(of: "-fdepscan-prefix-map=/var/work/pkg=/^src")
    let homeIndex = args.firstIndex(of: "-fdepscan-prefix-map=/var/home/runner=/^home")
    #expect(customIndex != nil)
    #expect(rootIndex != nil)
    #expect(homeIndex != nil)
    if let customIndex, let rootIndex {
      #expect(customIndex < rootIndex, "custom subdirectory map must precede package root map")
    }
    if let rootIndex, let homeIndex {
      #expect(rootIndex < homeIndex, "package root map must precede home map")
    }
  }

  private static func restoreEnv(_ key: String, _ value: String?) {
    if let value {
      setenv(key, value, 1)
    } else {
      unsetenv(key)
    }
  }

  @Test
  static func compileCacheFlagsAbsentWhenDisabled() {
    let priorEnabled = getenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED").map { String(cString: $0) }
    let priorPath = getenv("SWIFT_MK_SWIFTPM_CACHE_PATH").map { String(cString: $0) }
    let priorArgs = getenv("SWIFT_MK_SWIFTPM_CACHE_ARGS").map { String(cString: $0) }
    defer {
      if let value = priorEnabled {
        setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED")
      }
      if let value = priorPath {
        setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_PATH")
      }
      if let value = priorArgs {
        setenv("SWIFT_MK_SWIFTPM_CACHE_ARGS", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
      }
    }
    unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
    unsetenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED")
    setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", "/tmp/x", 1)
    #expect(!SwiftPM.cacheArguments().contains("-explicit-module-build"))

    setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", "NO", 1)
    #expect(!SwiftPM.cacheArguments().contains("-explicit-module-build"))
  }

  @Test
  static func compileCachePathDisableTokenIsIgnored() {
    // The engine owns the compile cache with no consumer opt-out, so a disable token on
    // the store path is ignored: with the enable flag YES, the flags are still injected.
    let priorEnabled = getenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED").map { String(cString: $0) }
    let priorPath = getenv("SWIFT_MK_SWIFTPM_CACHE_PATH").map { String(cString: $0) }
    let priorArgs = getenv("SWIFT_MK_SWIFTPM_CACHE_ARGS").map { String(cString: $0) }
    setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", "YES", 1)
    setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", "off", 1)
    unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
    defer {
      if let value = priorEnabled {
        setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED")
      }
      if let value = priorPath {
        setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_PATH")
      }
      if let value = priorArgs {
        setenv("SWIFT_MK_SWIFTPM_CACHE_ARGS", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
      }
    }
    #expect(SwiftPM.cacheArguments().contains("-explicit-module-build"))
  }

  @Test
  static func compileCacheDiagnosticsFlagAppendedWhenSet() {
    let priorEnabled = getenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED").map { String(cString: $0) }
    let priorPath = getenv("SWIFT_MK_SWIFTPM_CACHE_PATH").map { String(cString: $0) }
    let priorDiag = getenv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS").map { String(cString: $0) }
    let priorArgs = getenv("SWIFT_MK_SWIFTPM_CACHE_ARGS").map { String(cString: $0) }
    setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", "YES", 1)
    setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", "/tmp/x", 1)
    setenv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS", "1", 1)
    unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
    defer {
      if let value = priorEnabled {
        setenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED")
      }
      if let value = priorPath {
        setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_PATH")
      }
      if let value = priorDiag {
        setenv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS")
      }
      if let value = priorArgs {
        setenv("SWIFT_MK_SWIFTPM_CACHE_ARGS", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
      }
    }
    #expect(SwiftPM.cacheArguments().contains("-Rcache-compile-job"))
  }

  @Test
  static func cacheArgumentsHonorsRequestEnvironmentOverrides() {
    let priorPath = getenv("SWIFT_MK_SWIFTPM_CACHE_PATH").map { String(cString: $0) }
    let priorArgs = getenv("SWIFT_MK_SWIFTPM_CACHE_ARGS").map { String(cString: $0) }
    setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", "/tmp/parent-cas", 1)
    setenv("SWIFT_MK_SWIFTPM_CACHE_ARGS", "--scratch-path /tmp/parent", 1)
    defer {
      if let value = priorPath {
        setenv("SWIFT_MK_SWIFTPM_CACHE_PATH", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_PATH")
      }
      if let value = priorArgs {
        setenv("SWIFT_MK_SWIFTPM_CACHE_ARGS", value, 1)
      } else {
        unsetenv("SWIFT_MK_SWIFTPM_CACHE_ARGS")
      }
    }
    let request = SwiftPM.Request(
      environment: [
        "SWIFT_MK_SWIFTPM_CACHE_ARGS": "--scratch-path /tmp/override",
        "SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED": "YES",
        "SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED": "YES",
        "SWIFT_MK_SWIFTPM_CACHE_PATH": "/tmp/override-cas",
      ])
    let args = SwiftPM.cacheArguments(for: request)
    #expect(args.contains("/tmp/override"))
    #expect(!args.contains("/tmp/parent"))
    #expect(args.contains("/tmp/override-cas"))
    #expect(!args.contains("/tmp/parent-cas"))
  }

  @Test
  static func executablePathJoinsBinPathAndProduct() {
    #expect(
      SwiftPM.executablePath(binPath: "/x/.build/debug", product: "Tool") == "/x/.build/debug/Tool")
    #expect(SwiftPM.executablePath(binPath: nil, product: "Tool") == nil)
    #expect(SwiftPM.executablePath(binPath: "/x/.build/debug", product: nil) == nil)
  }
}

// MARK: - SwiftPM Remote CAS Tests

extension SwiftPMTests {
  private struct RemoteCASFixture {
    let tempRoot: URL
    let developerDir: URL
    let pluginFile: URL
    let socketFile: URL
    let baseEnvironment: [String: String]
  }

  private static func withRemoteCASFixture(_ body: (RemoteCASFixture) throws -> Void) throws {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(
      "swift-mk-swiftpm-cas-\(UUID().uuidString)", isDirectory: true)
    let developerDir = tempRoot.appendingPathComponent("dev", isDirectory: true)
    let libDir = developerDir.appendingPathComponent("usr/lib", isDirectory: true)
    let pluginFile = libDir.appendingPathComponent("libToolchainCASPlugin.dylib")
    let socketFile = tempRoot.appendingPathComponent("cas.sock")
    try FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)
    try Data().write(to: pluginFile)
    try Data().write(to: socketFile)
    defer {
      let removal = Result { try FileManager.default.removeItem(at: tempRoot) }
      if case .failure(let error) = removal {
        Issue.record("could not remove temp dir \(tempRoot.path): \(error)")
      }
    }
    let baseEnvironment: [String: String] = [
      "SWIFT_MK_SWIFTPM_CACHE_ARGS": "",
      "SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED": "YES",
      "SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED": "YES",
      "SWIFT_MK_SWIFTPM_CACHE_PATH": "/tmp/local-cas",
      "SWIFT_MK_CAS_REMOTE_SERVICE_PATH": socketFile.path,
      "DEVELOPER_DIR": developerDir.path,
      "SWIFT_MK_SWIFTPM_REMOTE_CAS": "",
    ]
    try body(
      RemoteCASFixture(
        tempRoot: tempRoot,
        developerDir: developerDir,
        pluginFile: pluginFile,
        socketFile: socketFile,
        baseEnvironment: baseEnvironment))
  }

  @Test
  static func remoteCASPluginFlagsAppendedForNativeAndOmittedForSwiftbuild() throws {
    try withRemoteCASFixture { fixture in
      let nativeRequest = SwiftPM.Request(environment: fixture.baseEnvironment)
      let nativeArgs = SwiftPM.cacheArguments(for: nativeRequest)
      #expect(nativeArgs.contains("-cas-plugin-path"))
      #expect(nativeArgs.contains(fixture.pluginFile.path))
      #expect(nativeArgs.contains("remote-service-path=\(fixture.socketFile.path)"))
      #expect(nativeArgs.contains("-fcas-plugin-path"))
      #expect(nativeArgs.contains("-fcas-plugin-option"))

      var swiftbuildEnv = fixture.baseEnvironment
      swiftbuildEnv["SWIFT_MK_SWIFTPM_REMOTE_CAS"] = "1"
      let swiftbuildRequest = SwiftPM.Request(
        extraArguments: ["--build-system", "swiftbuild"],
        environment: swiftbuildEnv)
      let swiftbuildArgs = SwiftPM.cacheArguments(for: swiftbuildRequest)
      #expect(!swiftbuildArgs.contains("-cas-plugin-path"))
      #expect(!swiftbuildArgs.contains("-fcas-plugin-path"))
      #expect(!swiftbuildArgs.contains("--build-system"))
    }
  }

  @Test
  static func remoteCASPluginFlagsHonorToggleAndRequireExistingPaths() throws {
    try withRemoteCASFixture { fixture in
      let bareWithoutToggle = SwiftPM.compileCacheArguments(
        environment: fixture.baseEnvironment,
        buildSystem: nil,
        developerDir: fixture.developerDir.path)
      #expect(!bareWithoutToggle.contains("-cas-plugin-path"))

      var toggleEnv = fixture.baseEnvironment
      toggleEnv["SWIFT_MK_SWIFTPM_REMOTE_CAS"] = "1"
      let bareWithToggle = SwiftPM.compileCacheArguments(
        environment: toggleEnv,
        buildSystem: nil,
        developerDir: fixture.developerDir.path)
      #expect(bareWithToggle.contains("-cas-plugin-path"))
      #expect(bareWithToggle.contains("-fcas-plugin-path"))

      var missingSocketEnv = fixture.baseEnvironment
      missingSocketEnv["SWIFT_MK_CAS_REMOTE_SERVICE_PATH"] =
        fixture.tempRoot.appendingPathComponent("missing.sock").path
      let missingSocketRequest = SwiftPM.Request(environment: missingSocketEnv)
      #expect(!SwiftPM.cacheArguments(for: missingSocketRequest).contains("-cas-plugin-path"))

      var overrideEnv = fixture.baseEnvironment
      overrideEnv["SWIFT_MK_SWIFTPM_CACHE_ARGS"] = "--build-system swiftbuild"
      let nativeOverrideRequest = SwiftPM.Request(
        extraArguments: ["--build-system", "native"],
        environment: overrideEnv)
      let overrideArgs = SwiftPM.cacheArguments(for: nativeOverrideRequest)
      #expect(overrideArgs.contains("-cas-plugin-path"))
      #expect(overrideArgs.contains("-fcas-plugin-path"))

      let missingDylibArgs = SwiftPM.compileCacheArguments(
        environment: fixture.baseEnvironment,
        buildSystem: "native",
        developerDir: fixture.tempRoot.appendingPathComponent("empty-dev").path)
      #expect(!missingDylibArgs.contains("-cas-plugin-path"))
    }
  }

  #if os(macOS)
    @Test
    static func crossDirectorySwiftPMBuildHitsSharedCAS() throws {
      let manager = FileManager.default
      let root = manager.temporaryDirectory.appendingPathComponent(
        "swiftpm-cas-cross-dir-\(UUID().uuidString)", isDirectory: true)
      defer { try? manager.removeItem(at: root) }

      let casDir = root.appendingPathComponent("cas", isDirectory: true)
      let dirA = root.appendingPathComponent("runner-admin/pkg", isDirectory: true)
      let dirB = root.appendingPathComponent("runner-hosted/pkg", isDirectory: true)
      let manifest = """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(
          name: "CrossDirDemo",
          targets: [.target(name: "CrossDirDemo")]
        )
        """
      let source = "public func answer() -> Int { 42 }\n"

      for dir in [dirA, dirB] {
        let srcDir = dir.appendingPathComponent("Sources/CrossDirDemo", isDirectory: true)
        try manager.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try manifest.write(
          to: dir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try source.write(
          to: srcDir.appendingPathComponent("Demo.swift"), atomically: true, encoding: .utf8)
      }

      let envA: [String: String] = [
        "SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED": "YES",
        "SWIFT_MK_SWIFTPM_CACHE_PATH": casDir.path,
        "SWIFT_MK_CAS_REMOTE_SERVICE_PATH": "",
        "SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS": "\(dirA.path)=/^custom",
      ]
      let argsA =
        ["build", "--package-path", dirA.path]
        + SwiftPM.cacheArguments(for: SwiftPM.Request(packagePath: dirA.path, environment: envA))
      let first = Shell.run("swift", argsA)
      #expect(first.status == 0, "first build failed: \(first.stdout)\n\(first.stderr)")

      let envB: [String: String] = [
        "SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED": "YES",
        "SWIFT_MK_SWIFTPM_CACHE_PATH": casDir.path,
        "SWIFT_MK_CAS_REMOTE_SERVICE_PATH": "",
        "SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS": "\(dirB.path)=/^custom",
      ]
      let argsB =
        ["build", "--package-path", dirB.path]
        + SwiftPM.cacheArguments(for: SwiftPM.Request(packagePath: dirB.path, environment: envB))
      let second = Shell.run("swift", argsB)
      #expect(second.status == 0, "second build failed: \(second.stdout)\n\(second.stderr)")
      let combined = second.stdout + "\n" + second.stderr
      #expect(
        combined.contains("cache hit for input file"),
        "expected cross-directory CAS hit, got:\n\(combined)")
    }
  #endif
}
