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
  /// The shared SwiftPM cache flags the make layer computes, injected by the engine so
  /// no consumer hand-rolls them. Includes compilation-cache flags when the engine's
  /// `SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED` flag is YES.
  public static func cacheArguments(for request: Request? = nil) -> [String] {
    var args = Env.words(Env.get("SWIFT_MK_SWIFTPM_CACHE_ARGS"))
    let compileFlags = compileCacheArguments(
      packagePath: request?.packagePath,
      environment: request?.environment ?? [:])
    args.append(contentsOf: compileFlags)
    if !compileFlags.isEmpty {
      args.append(contentsOf: ["--build-system", "native"])
    }
    return args
  }

  /// The LLVM compilation-cache flags for `swift build`/`swift test` when the enable
  /// flag is YES and the CAS store path is usable. The make layer sets the enable flag
  /// on by default on any toolchain that supports `-cache-compile-job` (Swift 6.3+) and
  /// to NO otherwise, so these flags never reach an unsupporting compiler.
  ///
  /// When `SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED` is YES, C++ targets also use the
  /// same LLVM CAS store via `-Xcxx` (never `-Xcc`, which collides with `swiftc`'s
  /// Objective-C Clang importer).
  ///
  /// Internal, not private, so the dead-code gate forwards the same flags to periphery's
  /// own `swift build`. A gate build in a different module mode than the product build
  /// leaves `.build/Modules/*.swiftmodule` the explicit-module-build product build cannot
  /// reuse, so both must build in one mode.
  static func compileCacheArguments(
    packagePath: String? = nil,
    environment: [String: String] = [:]
  ) -> [String] {
    guard environmentValue("SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED", in: environment) == "YES"
    else {
      return []
    }
    // Resolve the store path the same way the cache-path list does. The engine owns
    // this cache with no consumer opt-out, so a disable token is ignored (the value only
    // relocates the store), and the path always resolves.
    guard
      let path = Toolchain.resolvedSharedCachePath(
        "SWIFT_MK_SWIFTPM_CACHE_PATH",
        defaultSubdirectory: "SwiftPMCompilationCache",
        honorDisableToken: false)
    else {
      return []
    }
    let diagnosticsEnabled = isTruthy(
      environmentValue("SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS", in: environment))
    var flags: [String] = [
      "-Xswiftc",
      "-explicit-module-build",
      "-Xswiftc",
      "-cache-compile-job",
      "-Xswiftc",
      "-cas-path",
      "-Xswiftc",
      path,
      "-Xswiftc",
      "-scanner-prefix-map-sdk",
      "-Xswiftc",
      "/^sdk",
      "-Xswiftc",
      "-scanner-prefix-map-toolchain",
      "-Xswiftc",
      "/^toolchain",
    ]
    if diagnosticsEnabled {
      flags.append(contentsOf: ["-Xswiftc", "-Rcache-compile-job"])
    }
    if environmentValue("SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED", in: environment) == "YES" {
      flags.append(contentsOf: [
        "-Xcxx", "-fdepscan=inline",
        "-Xcxx", "-fdepscan-prefix-map-sdk=/^sdk",
        "-Xcxx", "-fdepscan-prefix-map-toolchain=/^toolchain",
      ])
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

  /// Build ordered `-fdepscan-prefix-map` pairs (`old=new`). Custom entries from
  /// `SWIFT_MK_SWIFTPM_CXX_PREFIX_MAPS` appear before the package root so more specific
  /// subdirectory prefixes match first.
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

  /// Whether a raw env-variable value is truthy. Matches the same token set as the
  /// swift.mk `filter` lists for `_DIAGNOSTICS` flags.
  private static func isTruthy(_ value: String) -> Bool {
    ["1", "true", "yes", "on"].contains(value.lowercased())
  }
}
