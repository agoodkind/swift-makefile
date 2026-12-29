//
//  BuildSettingsTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Testing

@testable import SwiftMkCore

// MARK: - BuildSettingsTests

enum BuildSettingsTests {
  private static let flags = [
    "--enable-dependency-cache", "--enable-build-manifest-caching", "--manifest-cache", "shared",
  ]
  private static let current = ToolchainInfo(
    majorVersion: 27, swiftCompileCache: true, cxxCompileCache: true, packageCacheArguments: flags)
  private static let make = "/Applications/Xcode.app/Contents/Developer/usr/bin/make"

  @Test(arguments: ["", "  \t "])
  static func emptyExportsUseTheDefaults(_ blank: String) {
    let names = [
      "SWIFT_MK_ROOT", "SWIFT_MK_BIN", "SWIFT_MK_CACHE_ROOT", "SWIFT_MK_MODULE_CACHE",
      "SWIFT_MK_SPM_CACHE", "SWIFT_MK_XCODE_CACHE_PATH", "SWIFT_MK_SWIFTPM_CACHE_PATH",
      "SWIFT_MK_SWIFT_CACHE", "SWIFT_MK_SWIFTPM_CACHE", "SWIFT_MK_SWIFTPM_CACHE_ARGS",
      "SWIFT_MK_XCODE_CACHE", "SWIFT_MK_XCODE_CACHE_PREFIX_MAP", "SWIFT_XCODE_CONFIGURATION",
      "SWIFT_XCODE_GENERATOR", "SWIFT_BUILD_CMD", "SWIFT_TEST_CMD", "SWIFT_GENERATE_CMD",
    ]
    for scheme in ["", "Example"] {
      let environment = ["PWD": "/work", "HOME": "/home", "SWIFT_XCODE_SCHEME": scheme]
      let defaults = BuildSettings.resolve(environment: environment, toolchain: current)
      var exported = environment
      for name in names { exported[name] = blank }
      let actual = BuildSettings.resolve(environment: exported, toolchain: current)
      #expect(actual == defaults)
      #expect(actual["SWIFT_MK_MODULE_CACHE"] == "/home/Library/Caches/swift-mk/ModuleCache")
      #expect(actual["SWIFT_BUILD_CMD"]?.contains("/work/.make/swift-mk") == true)
    }
  }

  @Test
  static func explicitProjectWithoutASchemeEnablesXcodeCoverage() {
    let resolved = BuildSettings.resolve(
      environment: ["SWIFT_XCODE_PROJECT": "SMCFanApp.xcodeproj"], toolchain: current)
    #expect(resolved["SWIFT_MK_XCODE_BUILD"] == "1")
  }

  /// These five consumers use the shared cache and keep build output in their own checkouts.
  @Test
  static func resolvesConsumerSettings() {
    let tunnel = "swift Tools/cell-tunnel-dev.swift"
    let lmd = "SWIFT_MK_BIN='/work/lmd/.make/swift-mk' swift Tools/lmd-dev.swift"
    checkConsumer(
      "iphone-cell-tunnel", directory: "build/DerivedData",
      overrides: [
        "SWIFT_BUILD_CMD": "\(tunnel) compile all Debug",
        "SWIFT_VERIFY_BUILD_CMD": "\(tunnel) compile all Debug",
        "SWIFT_TEST_CMD": "\(tunnel) test",
        "SWIFT_XCODE_PREBUILD_CMD": "\(tunnel) prebuild",
        "SWIFT_CLEAN_CMD": "\(tunnel) clean",
      ])
    checkConsumer(
      "lmd", directory: nil,
      overrides: [
        "SWIFT_BUILD_CMD": "\(lmd) build Debug",
        "SWIFT_TEST_CMD": "\(lmd) test",
        "SWIFT_DEPLOY_CMD": "\(lmd) install Debug",
        "SWIFT_CLEAN_CMD": "\(lmd) clean",
        "SWIFT_GENERATE_CMD":
          "\(make) --silent --no-print-directory -f Tools/prepare-sources/prepare.mk prepare-sources",
      ])
    checkConsumer(
      "macos-fan-curve", directory: "build/Analyze/DeadcodeDerivedData",
      overrides: [
        "SWIFT_BUILD_CMD": "\(make) app-local",
        "SWIFT_TEST_CMD": "\(make) test-local",
        "SWIFT_GENERATE_CMD": "\(make) generate-project",
        "SWIFT_ANALYZE_CMD": "\(make) xcode-analyze swiftlint-analyze",
      ])
    let smc = checkConsumer(
      "macos-smc-fan", directory: "build",
      overrides: [
        "SWIFT_XCODE_GENERATOR": "xcodegen",
        "SWIFT_XCODE_COVERAGE_CONFIGURATION": "Release",
        "SWIFT_XCODE_SCHEME": "SMCFanApp",
        "SWIFT_XCODE_PROJECT": "SMCFanApp.xcodeproj",
        "SWIFT_TEST_MODE": "spm",
        "SWIFT_BUILD_CMD": "\(make) _SWIFT_MK_PROVISIONED=1 build-local",
        "SWIFT_DEPLOY_CMD": "\(make) _SWIFT_MK_PROVISIONED=1 install-helper",
      ])
    #expect(
      Env.shellWords(smc["SWIFT_TEST_CMD"] ?? "") == [
        "/work/macos-smc-fan/.make/swift-mk", "toolchain", "swiftpm", "test",
      ])
    let safari = checkConsumer(
      "ipvfoo/safari", directory: nil,
      overrides: [
        "SWIFT_XCODE_WORKSPACE": "IPvFoo.xcworkspace", "SWIFT_XCODE_SCHEME": "IPvFoo",
        "SWIFT_XCODE_CONFIGURATION": "Release",
      ])
    let engine = "/work/ipvfoo/safari/.make/swift-mk"
    for (setting, action, configuration) in [
      ("SWIFT_BUILD_CMD", "build", "Release"), ("SWIFT_TEST_CMD", "test", "Debug"),
    ] {
      #expect(
        Env.shellWords(safari[setting] ?? "") == [
          engine, "toolchain", action, "--generator", "tuist", "--workspace", "IPvFoo.xcworkspace",
          "--scheme", "IPvFoo", "--configuration", configuration, "--derived-data-path",
          "/work/ipvfoo/safari/.derived-data",
        ])
    }
    #expect(
      Env.shellWords(safari["SWIFT_GENERATE_CMD"] ?? "") == [
        engine, "toolchain", "install", "--generator", "tuist", "&&",
        engine, "toolchain", "generate", "--generator", "tuist",
      ])
  }

  @discardableResult
  private static func checkConsumer(
    _ project: String,
    directory: String?,
    overrides: [String: String]
  ) -> [String: String] {
    let root = "/work/" + project
    var input = overrides
    input["SWIFT_MK_ROOT"] = root
    input["HOME"] = "/home/developer"
    input["SWIFT_MK_DERIVED_DATA"] = directory
    let settings = BuildSettings.resolve(environment: input, toolchain: current)
    for (key, value) in overrides {
      #expect(settings[key] == value)
    }
    let cache = "/home/developer/Library/Caches/swift-mk"
    #expect(settings["SWIFT_MK_DERIVED_DATA"] == root + "/" + (directory ?? ".derived-data"))
    #expect(settings["SWIFT_MK_MODULE_CACHE"] == cache + "/ModuleCache")
    #expect(settings["SWIFT_MK_SPM_CACHE"] == cache + "/SourcePackages")
    #expect(settings["SWIFT_MK_XCODE_CACHE_PATH"] == cache + "/CompilationCache")
    #expect(settings["SWIFT_MK_SWIFTPM_CACHE_PATH"] == cache + "/SwiftPMCompilationCache")
    #expect(settings["SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED"] == "YES")
    #expect(settings["SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED"] == "YES")
    #expect(settings["SWIFT_MK_SWIFTPM_CACHE_ARGS"] == flags.joined(separator: " "))
    #expect(
      settings["SWIFT_MK_XCODEBUILD_ARGS"]
        == "COMPILATION_CACHE_ENABLE_CACHING=YES SWIFT_ENABLE_PREFIX_MAPPING=YES CLANG_ENABLE_PREFIX_MAPPING=YES COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES"
    )
    #expect(
      settings["SWIFT_MK_XCODEBUILD_NO_CACHE_ARGS"]
        == "COMPILATION_CACHE_ENABLE_CACHING=NO COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=NO"
    )
    return settings
  }

  @Test
  static func usesSupportedFlagsAndRespectsIndependentOverrides() {
    let older = ToolchainInfo(
      majorVersion: 25, swiftCompileCache: false, cxxCompileCache: false,
      packageCacheArguments: ToolchainInfo.packageFlags(help: "--manifest-cache <value>"))
    let defaults = BuildSettings.resolve(environment: ["PWD": "/work"], toolchain: older)
    #expect(defaults["SWIFT_MK_XCODEBUILD_ARGS"] == "")
    #expect(defaults["SWIFT_MK_SWIFTPM_CACHE_ARGS"] == "--manifest-cache shared")
    #expect(defaults["SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED"] == "NO")
    #expect(defaults["SWIFT_MK_SWIFTPM_CXX_COMPILE_CACHE_ENABLED"] == "NO")
    #expect(
      Env.shellWords(defaults["SWIFT_BUILD_CMD"] ?? "") == [
        "/work/.make/swift-mk", "toolchain", "swiftpm", "build",
      ])

    let settings = BuildSettings.resolve(
      environment: [
        "SWIFT_MK_SWIFT_CACHE": "off", "SWIFT_MK_XCODE_CACHE": "yes",
        "SWIFT_MK_XCODE_CACHE_PREFIX_MAP": "0", "SWIFT_MK_XCODE_CACHE_DIAGNOSTICS": "on",
        "SWIFT_MK_CACHE_ROOT": "/Shared Cache", "SWIFT_MK_SPM_CACHE": "/packages",
        "SWIFT_MK_XCODE_CACHE_PATH": "off", "SWIFT_MK_ROOT": "/Repo With Spaces",
        "SWIFT_XCODE_SCHEME": "Test App", "SWIFT_XCODE_GENERATOR": "xcodegen",
        "SWIFT_XCODE_PROJECT": "Test App.xcodeproj", "SWIFT_XCODE_ALLOW_PROVISIONING_UPDATES": "1",
      ], toolchain: current)
    #expect(settings["SWIFT_MK_MODULE_CACHE"] == "/Shared Cache/ModuleCache")
    #expect(settings["SWIFT_MK_SPM_CACHE"] == "/packages")
    #expect(settings["SWIFT_MK_XCODE_CACHE_PATH"] == "off")
    #expect(settings["SWIFT_MK_SWIFTPM_CACHE_ARGS"] == "")
    #expect(settings["SWIFT_MK_SWIFTPM_COMPILE_CACHE_ENABLED"] == "YES")
    #expect(
      settings["SWIFT_MK_XCODEBUILD_ARGS"]
        == "COMPILATION_CACHE_ENABLE_CACHING=YES COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES"
    )
    #expect(
      Env.shellWords(settings["SWIFT_BUILD_CMD"] ?? "") == [
        "/Repo With Spaces/.make/swift-mk", "toolchain", "build", "--generator", "xcodegen",
        "--project", "Test App.xcodeproj", "--scheme", "Test App", "--configuration", "Debug",
        "--derived-data-path", "/Repo With Spaces/.derived-data", "--allow-provisioning-updates",
      ])
  }
}
