//
//  BuildSettings.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - ToolchainInfo

public struct ToolchainInfo: Sendable {
  let majorVersion: Int
  let swiftCompileCache: Bool
  let cxxCompileCache: Bool
  let packageCacheArguments: [String]

  public static func detect() -> ToolchainInfo {
    let swiftHelp = probe("swiftc", ["-frontend", "-help-hidden"])
    let clangHelp = probe("clang", ["-cc1", "-help"])
    let swiftCache = swiftHelp.contains("-cache-compile-job") || supportsSwiftCache()
    let cxxCache =
      clangHelp.contains("-fcache-compile-job")
      && probe("clang", ["--help-hidden"]).contains("-fdepscan=")
    return ToolchainInfo(
      majorVersion: xcodeMajorVersion(),
      swiftCompileCache: swiftCache,
      cxxCompileCache: cxxCache,
      packageCacheArguments: packageFlags(help: probe("swift", ["help", "build"])))
  }

  public static func xcodeMajorVersion() -> Int {
    #if os(macOS)
      let version = Toolchain.xcodeVersionString()
      guard let line = version.split(separator: "\n").first(where: { $0.hasPrefix("Xcode ") }),
        let major = line.dropFirst("Xcode ".count).split(separator: ".").first
      else { return 0 }
      return Int(major) ?? 0
    #else
      return 0
    #endif
  }

  static func packageFlags(help: String) -> [String] {
    let flags = ["--enable-dependency-cache", "--enable-build-manifest-caching"]
    var arguments = flags.filter { help.contains($0) }
    if help.contains("--manifest-cache") {
      arguments += ["--manifest-cache", "shared"]
    }
    return arguments
  }

  private static func supportsSwiftCache() -> Bool {
    let version = probe("swiftc", ["-version"])
    guard let match = version.firstMatch(of: /Swift version ([0-9]+)\.([0-9]+)/),
      let major = Int(match.1), let minor = Int(match.2)
    else { return false }
    let minimum = (6, 3)
    return (major, minor) >= minimum
  }

  private static func probe(_ tool: String, _ arguments: [String]) -> String {
    let command = ([tool] + arguments).joined(separator: " ")
    Output.debug("toolchain: checking \(command)")
    let result = Shell.run(tool, arguments)
    guard result.status == 0 else {
      Output.warning("toolchain: \(command) exited \(result.status): \(result.combined)")
      return ""
    }
    return result.combined
  }
}

// MARK: - BuildSettings

public enum BuildSettings {
  private typealias Settings = [String: String]

  private static let firstCacheVersion = 26
  private static let cacheSetting = "SWIFT_MK_SWIFT_CACHE"
  private static let swiftPMCache = "SWIFT_MK_SWIFTPM_CACHE"
  private static let xcodeCache = "SWIFT_MK_XCODE_CACHE"
  private static let prefixMap = "SWIFT_MK_XCODE_CACHE_PREFIX_MAP"
  private static let diagnostics = "SWIFT_MK_XCODE_CACHE_DIAGNOSTICS"
  private static let derivedData = "SWIFT_MK_DERIVED_DATA"
  private static let binary = "SWIFT_MK_BIN"

  static func prepare(_ target: String, requireSettings: Bool = true) -> Bool {
    if requireSettings, !RequiredSettings.check(command: target) { return false }
    Output.debug("make: resolving the toolchain and project settings for \(target)")
    let environment = ProcessInfo.processInfo.environment
    let settings = resolve(environment: environment, toolchain: .detect())
    for (name, value) in settings where value != environment[name] {
      guard setenv(name, value, 1) == 0 else {
        Output.error("make: cannot set \(name): \(String(cString: strerror(errno)))")
        return false
      }
    }
    return true
  }

  public static func resolve(
    environment: [String: String], toolchain: ToolchainInfo
  ) -> [String: String] {
    var settings = environment.filter { entry in
      !entry.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    resolvePaths(&settings)
    resolveCaches(&settings, toolchain: toolchain)
    resolveCommands(&settings)
    return settings
  }

  private static func resolvePaths(_ settings: inout Settings) {
    let directory =
      settings["SWIFT_MK_ROOT"] ?? settings["PWD"]
      ?? FileManager.default.currentDirectoryPath
    let root = URL(fileURLWithPath: directory, isDirectory: true)
    settings["SWIFT_MK_ROOT"] = root.path
    settings[binary] = settings[binary] ?? root.appendingPathComponent(".make/swift-mk").path
    let path = settings[derivedData] ?? ""
    let relative = path.trimmingCharacters(in: .whitespaces).isEmpty ? ".derived-data" : path
    settings[derivedData] =
      URL(fileURLWithPath: relative, relativeTo: root).standardizedFileURL.path

    let home = settings["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
    let cache = settings["SWIFT_MK_CACHE_ROOT"] ?? home + "/Library/Caches/swift-mk"
    settings["SWIFT_MK_CACHE_ROOT"] = cache
    for (key, folder) in [
      "SWIFT_MK_MODULE_CACHE": "ModuleCache", "SWIFT_MK_SPM_CACHE": "SourcePackages",
      "SWIFT_MK_XCODE_CACHE_PATH": "CompilationCache",
      "SWIFT_MK_SWIFTPM_CACHE_PATH": "SwiftPMCompilationCache",
    ] where settings[key] == nil {
      settings[key] = cache + "/" + folder
    }
  }

  private static func enabled(_ value: String?, automatic: Bool = false) -> Bool {
    switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "1", "true", "yes", "on":
      return true
    case "auto":
      return automatic
    default:
      return false
    }
  }

  public static func xcodeArguments(
    environment: [String: String], majorVersion: Int
  ) -> [String] {
    let automatic = majorVersion >= firstCacheVersion
    let cache = environment[xcodeCache] ?? environment[cacheSetting] ?? "auto"
    guard enabled(cache, automatic: automatic) else { return [] }
    var arguments = ["COMPILATION_CACHE_ENABLE_CACHING=YES"]
    if enabled(environment[prefixMap] ?? cache, automatic: automatic) {
      arguments += ["SWIFT_ENABLE_PREFIX_MAPPING=YES", "CLANG_ENABLE_PREFIX_MAPPING=YES"]
    }
    arguments.append("COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES")
    return arguments
  }

  private static func resolveCaches(_ settings: inout Settings, toolchain: ToolchainInfo) {
    settings["SWIFT_MK_XCODE_VERSION_MAJOR"] = String(toolchain.majorVersion)
    settings[cacheSetting] = settings[cacheSetting] ?? "auto"
    settings[xcodeCache] = settings[xcodeCache] ?? settings[cacheSetting]
    settings[swiftPMCache] = settings[swiftPMCache] ?? settings[cacheSetting]
    settings[prefixMap] = settings[prefixMap] ?? settings[xcodeCache]
    settings[diagnostics] = settings[diagnostics] ?? "false"
    let swiftDiagnostics = "SWIFT_MK_SWIFTPM_CACHE_DIAGNOSTICS"
    settings[swiftDiagnostics] = settings[swiftDiagnostics] ?? "false"
    let arguments = xcodeArguments(environment: settings, majorVersion: toolchain.majorVersion)
    settings["SWIFT_MK_XCODEBUILD_ARGS"] = arguments.joined(separator: " ")
    settings["SWIFT_MK_XCODEBUILD_NO_CACHE_ARGS"] =
      "COMPILATION_CACHE_ENABLE_CACHING=NO COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=NO"
    let packageArguments = "SWIFT_MK_SWIFTPM_CACHE_ARGS"
    if settings[packageArguments] == nil {
      let flags =
        enabled(settings[swiftPMCache], automatic: true)
        ? toolchain.packageCacheArguments : []
      settings[packageArguments] = flags.joined(separator: " ")
    }
    settings["SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED"] =
      toolchain.swiftCompileCache ? "YES" : "NO"
    settings["SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED"] =
      toolchain.cxxCompileCache ? "YES" : "NO"
  }

  private static func resolveCommands(_ settings: inout Settings) {
    let generator = settings["SWIFT_XCODE_GENERATOR"] ?? "tuist"
    settings["SWIFT_XCODE_GENERATOR"] = generator
    let configuration = settings["SWIFT_XCODE_CONFIGURATION"] ?? "Debug"
    settings["SWIFT_XCODE_CONFIGURATION"] = configuration
    let coverage = "SWIFT_XCODE_COVERAGE_CONFIGURATION"
    settings[coverage] = settings[coverage] ?? "Debug"
    let tool = Build.shellQuoted(settings[binary, default: ""]) + " toolchain"
    let scheme = (settings["SWIFT_XCODE_SCHEME"] ?? "").trimmingCharacters(in: .whitespaces)
    let build = "SWIFT_BUILD_CMD"
    let test = "SWIFT_TEST_CMD"
    let generate = "SWIFT_GENERATE_CMD"
    let containerKeys = ["SWIFT_XCODE_PROJECT", "SWIFT_XCODE_WORKSPACE"]
    if !scheme.isEmpty || containerKeys.contains(where: { settings[$0] != nil }) {
      settings["SWIFT_MK_XCODE_BUILD"] = "1"
    }
    if !scheme.isEmpty {
      let driver = generator == "xcode" ? "xcodegen" : generator
      let flag = "--generator " + Build.shellQuoted(driver)
      let container = driver == "xcodegen" ? "project" : "workspace"
      let path = settings["SWIFT_XCODE_" + container.uppercased()] ?? ""
      let project = "\(flag) --\(container) \(Build.shellQuoted(path))"
      let options = "\(project) --scheme \(Build.shellQuoted(scheme)) --configuration"
      let directory = Build.shellQuoted(settings[derivedData, default: ""])
      var arguments = "--derived-data-path \(directory)"
      if settings["SWIFT_XCODE_ALLOW_PROVISIONING_UPDATES"] == "1" {
        arguments += " --allow-provisioning-updates"
      }
      if generator != "xcode" {
        settings[generate] =
          settings[generate] ?? "\(tool) install \(flag) && \(tool) generate \(flag)"
      }
      if settings[test] == nil, settings["SWIFT_TEST_MODE"] != "spm" {
        settings[test] = "\(tool) test \(options) Debug \(arguments)"
      }
      if settings[build] == nil {
        let additional = settings["SWIFT_XCODE_BUILD_SETTINGS"] ?? ""
        let suffix = additional.isEmpty ? "" : " " + additional
        settings[build] =
          "\(tool) build \(options) \(Build.shellQuoted(configuration)) \(arguments)\(suffix)"
      }
    }
    settings[build] = settings[build] ?? "\(tool) swiftpm build"
    settings[test] = settings[test] ?? "\(tool) swiftpm test"
  }
}
