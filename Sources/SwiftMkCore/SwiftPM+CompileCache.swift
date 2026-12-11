//
//  SwiftPM+CompileCache.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-06.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - SwiftPM Compile Cache

extension SwiftPM {
  struct RemoteCASConfig: Equatable, Sendable {
    let pluginPath: String
    let servicePath: String
  }

  public static func cacheArguments(for request: Request? = nil) -> [String] {
    let environment = request?.environment ?? [:]
    var args = Env.words(environmentValue("SWIFT_MK_SWIFTPM_CACHE_ARGS", in: environment))
    let explicitBuildSystem = buildSystemOption(in: args + (request?.extraArguments ?? []))
    let effectiveBuildSystem = explicitBuildSystem ?? "native"
    let compileFlags = compileCacheArguments(
      packagePath: request?.packagePath,
      environment: environment,
      buildSystem: effectiveBuildSystem)
    args.append(contentsOf: compileFlags)
    if !compileFlags.isEmpty, explicitBuildSystem == nil {
      args.append(contentsOf: ["--build-system", "native"])
    }
    return args
  }

  /// LLVM compilation-cache flags for Swift and (when supported) C++ targets.
  /// C++ flags use `-Xcxx` rather than `-Xcc` so they do not reach `swiftc`'s Clang importer.
  static func compileCacheArguments(
    packagePath: String? = nil,
    environment: [String: String] = [:],
    buildSystem: String? = nil,
    developerDir: String? = nil
  ) -> [String] {
    guard environmentValue("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", in: environment) == "YES"
    else {
      return []
    }
    guard
      let path = Toolchain.resolvedSharedCachePath(
        "SWIFT_MK_SWIFTPM_CACHE_PATH",
        defaultSubdirectory: "SwiftPMCompilationCache",
        honorDisableToken: false,
        environment: environment)
    else {
      return []
    }
    let diagnosticsEnabled = isTruthy(
      environmentValue("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS", in: environment))
    let remoteCAS = remoteCASConfig(
      buildSystem: buildSystem,
      environment: environment,
      developerDir: developerDir)
    var flags: [String] = [
      "-Xswiftc", "-explicit-module-build",
      "-Xswiftc", "-cache-compile-job",
      "-Xswiftc", "-cas-path", "-Xswiftc", path,
    ]
    if let remoteCAS {
      flags.append(contentsOf: [
        "-Xswiftc", "-cas-plugin-path", "-Xswiftc", remoteCAS.pluginPath,
        "-Xswiftc", "-cas-plugin-option",
        "-Xswiftc", "remote-service-path=\(remoteCAS.servicePath)",
      ])
    }
    #if os(macOS)
      // Linux uses `/` as its SDK path, which Clang rejects in -fdepscan-prefix-map.
      flags.append(contentsOf: [
        "-Xswiftc", "-scanner-prefix-map-sdk", "-Xswiftc", "/^sdk",
        "-Xswiftc", "-scanner-prefix-map-toolchain", "-Xswiftc", "/^toolchain",
      ])
    #endif
    if diagnosticsEnabled {
      flags.append(contentsOf: ["-Xswiftc", "-Rcache-compile-job"])
    }
    if environmentValue("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED", in: environment) == "YES" {
      flags.append(
        contentsOf: cxxCompileCacheArguments(
          casPath: path,
          packagePath: packagePath,
          environment: environment,
          diagnosticsEnabled: diagnosticsEnabled,
          remoteCAS: remoteCAS))
    }
    return flags
  }

  private static func cxxCompileCacheArguments(
    casPath: String,
    packagePath: String?,
    environment: [String: String],
    diagnosticsEnabled: Bool,
    remoteCAS: RemoteCASConfig?
  ) -> [String] {
    var flags: [String] = ["-Xcxx", "-fdepscan=inline"]
    #if os(macOS)
      flags.append(contentsOf: [
        "-Xcxx", "-fdepscan-prefix-map-sdk=/^sdk",
        "-Xcxx", "-fdepscan-prefix-map-toolchain=/^toolchain",
      ])
    #endif
    for mapping in cxxPrefixMaps(packagePath: packagePath, environment: environment) {
      flags.append(contentsOf: ["-Xcxx", "-fdepscan-prefix-map=\(mapping)"])
    }
    flags.append(contentsOf: [
      "-Xcxx", "-Xclang", "-Xcxx", "-fcache-compile-job",
      "-Xcxx", "-Xclang", "-Xcxx", "-fcas-path",
      "-Xcxx", "-Xclang", "-Xcxx", casPath,
    ])
    if let remoteCAS {
      flags.append(contentsOf: [
        "-Xcxx", "-Xclang", "-Xcxx", "-fcas-plugin-path",
        "-Xcxx", "-Xclang", "-Xcxx", remoteCAS.pluginPath,
        "-Xcxx", "-Xclang", "-Xcxx", "-fcas-plugin-option",
        "-Xcxx", "-Xclang", "-Xcxx", "remote-service-path=\(remoteCAS.servicePath)",
      ])
    }
    if diagnosticsEnabled {
      flags.append(contentsOf: ["-Xcxx", "-Rcompile-job-cache"])
    }
    return flags
  }

  static func buildSystemOption(in arguments: [String]) -> String? {
    for (index, argument) in arguments.enumerated() {
      if argument == "--build-system", index + 1 < arguments.count {
        return arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      }
      if argument.hasPrefix("--build-system=") {
        let value = String(argument.dropFirst("--build-system=".count))
          .trimmingCharacters(in: .whitespacesAndNewlines)
          .lowercased()
        return value.isEmpty ? nil : value
      }
    }
    return nil
  }

  /// Resolves remote CAS plugin configuration for SwiftPM builds. Returns nil
  /// under `--build-system swiftbuild`, because swiftbuild injects
  /// `-Xcc -ivfsstatcache` which fails in CAS VFS mode.
  static func remoteCASConfig(
    buildSystem: String?,
    environment: [String: String] = [:],
    developerDir: String? = nil
  ) -> RemoteCASConfig? {
    let normalizedBuildSystem = buildSystem?.lowercased()
    if normalizedBuildSystem == "swiftbuild" {
      return nil
    }
    let explicitRemoteEnable = isTruthy(
      environmentValue("SWIFT_MK_SWIFTPM_REMOTE_CAS", in: environment))
    guard normalizedBuildSystem == "native" || explicitRemoteEnable else {
      return nil
    }
    guard let servicePath = Toolchain.resolvedRemoteCASServicePath(environment: environment) else {
      return nil
    }
    guard
      let pluginPath = resolvedCASPluginPath(
        environment: environment,
        developerDir: developerDir)
    else {
      return nil
    }
    return RemoteCASConfig(pluginPath: pluginPath, servicePath: servicePath)
  }

  static func resolvedCASPluginPath(
    environment: [String: String] = [:],
    developerDir: String? = nil
  ) -> String? {
    let resolvedDir: String
    if let developerDir, !developerDir.isEmpty {
      resolvedDir = developerDir
    } else {
      let envDeveloperDir = environmentValue("DEVELOPER_DIR", in: environment)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if !envDeveloperDir.isEmpty {
        resolvedDir = envDeveloperDir
      } else {
        Output.debug("swiftpm: probing developer directory for CAS plugin")
        let probe = Shell.run("xcode-select", ["-p"])
        let trimmed = probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard probe.status == 0, !trimmed.isEmpty else {
          return nil
        }
        resolvedDir = trimmed
      }
    }
    let candidate = (resolvedDir as NSString).appendingPathComponent(
      "usr/lib/libToolchainCASPlugin.dylib")
    guard FileManager.default.fileExists(atPath: candidate) else {
      return nil
    }
    return candidate
  }

  private static func environmentValue(
    _ key: String,
    in environment: [String: String]
  ) -> String {
    if let overrideValue = environment[key] {
      return overrideValue
    }
    return Env.get(key)
  }

  private static func cxxPrefixMaps(
    packagePath: String?,
    environment: [String: String]
  ) -> [String] {
    var mappings: [String] = []
    var seen: Set<String> = []

    func appendMapping(oldPath: String, replacement: String) {
      let trimmedOld = oldPath.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmedReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedOld.isEmpty, !trimmedReplacement.isEmpty else {
        return
      }
      let standardized = URL(fileURLWithPath: trimmedOld).standardizedFileURL.path
      let resolved = URL(fileURLWithPath: standardized).resolvingSymlinksInPath().path
      for candidate in [standardized, resolved] {
        let entry = "\(candidate)=\(trimmedReplacement)"
        if seen.insert(entry).inserted {
          mappings.append(entry)
        }
      }
    }

    let rawCustom = environmentValue("SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS", in: environment)
    for line in rawCustom.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let equalsIndex = trimmed.firstIndex(of: "=") else {
        continue
      }
      let oldPath = String(trimmed[..<equalsIndex])
      let replacement = String(trimmed[trimmed.index(after: equalsIndex)...])
      appendMapping(oldPath: oldPath, replacement: replacement)
    }

    let rawRoot = packagePath ?? FileManager.default.currentDirectoryPath
    appendMapping(oldPath: rawRoot, replacement: "/^src")
    return mappings
  }

  private static func isTruthy(_ value: String) -> Bool {
    ["1", "true", "yes", "on"].contains(value.lowercased())
  }
}
