//
//  SwiftPM+CompileCache.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-06.
//  Copyright © 2026, all rights reserved.
//

import Foundation
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// MARK: - SwiftPM Compile Cache

extension SwiftPM {
  struct RemoteCASConfig: Equatable, Sendable {
    let pluginPath: String
    let servicePath: String
  }

  public static func cacheArguments(for request: Request? = nil) -> [String] {
    let environment = request?.environment ?? [:]
    var args = Env.words(Env.get("SWIFT_MK_SWIFTPM_CACHE_ARGS", in: environment) ?? "")
    let explicitBuildSystem = optionValue(
      "--build-system", in: args + (request?.extraArguments ?? []))?.lowercased()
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
    guard Env.get("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", in: environment) == "YES"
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
      for mapping in swiftPrefixMaps(packagePath: packagePath, environment: environment) {
        if let eq = mapping.firstIndex(of: "=") {
          let oldPath = String(mapping[..<eq])
          let replacement = String(mapping[mapping.index(after: eq)...])
          flags.append(contentsOf: [
            "-Xswiftc", "-scanner-prefix-map-paths", "-Xswiftc", oldPath, "-Xswiftc", replacement,
          ])
        }
      }
    #endif
    flags.append(contentsOf: ["-Xswiftc", "-Rcache-compile-job"])
    if Env.get("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED", in: environment) == "YES" {
      flags.append(
        contentsOf: cxxCompileCacheArguments(
          casPath: path,
          packagePath: packagePath,
          environment: environment,
          remoteCAS: remoteCAS))
    }
    return flags
  }

  private static func cxxCompileCacheArguments(
    casPath: String,
    packagePath: String?,
    environment: [String: String],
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
    flags.append(contentsOf: ["-Xcxx", "-Rcompile-job-cache"])
    return flags
  }

  static func optionValue(_ flag: String, in arguments: [String]) -> String? {
    let prefix = "\(flag)="
    for index in arguments.indices.reversed() {
      let argument = arguments[index]
      let rawValue: String
      if argument == flag, index + 1 < arguments.count {
        rawValue = arguments[index + 1]
      } else if argument.hasPrefix(prefix) {
        rawValue = String(argument.dropFirst(prefix.count))
      } else {
        continue
      }
      let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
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
      Env.get("SWIFT_MK_SWIFTPM_REMOTE_CAS", in: environment))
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
    let socket = CompilerActivity.scopedSocket(servicePath, environment: environment)
    return RemoteCASConfig(pluginPath: pluginPath, servicePath: socket)
  }

  static func resolvedCASPluginPath(
    environment: [String: String] = [:],
    developerDir: String? = nil
  ) -> String? {
    let resolvedDir: String
    if let developerDir, !developerDir.isEmpty {
      resolvedDir = developerDir
    } else if let envDeveloperDir = Env.get("DEVELOPER_DIR", in: environment)?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !envDeveloperDir.isEmpty
    {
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
    let candidate = (resolvedDir as NSString).appendingPathComponent(
      "usr/lib/libToolchainCASPlugin.dylib")
    guard FileManager.default.fileExists(atPath: candidate) else {
      return nil
    }
    return candidate
  }

  /// Prefix maps for Swift CAS scanning. Remaps only `.build` and `~/Library/Caches`
  /// (plus any custom maps) so `#filePath` in package sources and tests stays real on disk.
  static func swiftPrefixMaps(
    packagePath: String?,
    environment: [String: String]
  ) -> [String] {
    let rawRoot = packagePath ?? FileManager.default.currentDirectoryPath
    let buildRoot = (rawRoot as NSString).appendingPathComponent(".build")
    let rawHome =
      Env.get("HOME", in: environment) ?? FileManager.default.homeDirectoryForCurrentUser.path
    var extras: [(String, String)] = [(buildRoot, "/^build")]
    if !rawHome.isEmpty, rawHome != "/" {
      extras.append(((rawHome as NSString).appendingPathComponent("Library/Caches"), "/^caches"))
    }
    return buildPrefixMaps(extras: extras, environment: environment)
  }

  static func cxxPrefixMaps(
    packagePath: String?,
    environment: [String: String]
  ) -> [String] {
    let rawRoot = packagePath ?? FileManager.default.currentDirectoryPath
    let rawHome =
      Env.get("HOME", in: environment) ?? FileManager.default.homeDirectoryForCurrentUser.path
    var extras: [(String, String)] = [(rawRoot, "/^src")]
    if !rawHome.isEmpty, rawHome != "/" {
      extras.append((rawHome, "/^home"))
    }
    return buildPrefixMaps(extras: extras, environment: environment)
  }

  private static func buildPrefixMaps(
    extras: [(String, String)],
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
      var candidates = [standardized, resolved]
      if let real = realpath(standardized, nil) {
        candidates.append(String(cString: real))
        free(real)
      }
      for candidate in candidates {
        let entry = "\(candidate)=\(trimmedReplacement)"
        if seen.insert(entry).inserted {
          mappings.append(entry)
        }
      }
    }

    let rawCustom = Env.get("SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS", in: environment) ?? ""
    for line in rawCustom.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let equalsIndex = trimmed.firstIndex(of: "=") else {
        continue
      }
      let oldPath = String(trimmed[..<equalsIndex])
      let replacement = String(trimmed[trimmed.index(after: equalsIndex)...])
      appendMapping(oldPath: oldPath, replacement: replacement)
    }

    for (oldPath, replacement) in extras {
      appendMapping(oldPath: oldPath, replacement: replacement)
    }
    return mappings
  }

  private static func isTruthy(_ value: String?) -> Bool {
    guard let value else { return false }
    return ["1", "true", "yes", "on"].contains(value.lowercased())
  }
}
