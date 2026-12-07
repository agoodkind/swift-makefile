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
  public static func cacheArguments(for request: Request? = nil) -> [String] {
    let environment = request?.environment ?? [:]
    var args = Env.words(environmentValue("SWIFT_MK_SWIFTPM_CACHE_ARGS", in: environment))
    let compileFlags = compileCacheArguments(
      packagePath: request?.packagePath,
      environment: environment)
    args.append(contentsOf: compileFlags)
    if !compileFlags.isEmpty {
      args.append(contentsOf: ["--build-system", "native"])
    }
    return args
  }

  /// LLVM compilation-cache flags for Swift and (when supported) C++ targets.
  /// C++ flags use `-Xcxx` rather than `-Xcc` so they do not reach `swiftc`'s Clang importer.
  static func compileCacheArguments(
    packagePath: String? = nil,
    environment: [String: String] = [:]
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
    var flags: [String] = [
      "-Xswiftc", "-explicit-module-build",
      "-Xswiftc", "-cache-compile-job",
      "-Xswiftc", "-cas-path", "-Xswiftc", path,
    ]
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
      flags.append(contentsOf: ["-Xcxx", "-fdepscan=inline"])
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
        "-Xcxx", "-Xclang", "-Xcxx", path,
      ])
      if diagnosticsEnabled {
        flags.append(contentsOf: ["-Xcxx", "-Rcompile-job-cache"])
      }
    }
    return flags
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
