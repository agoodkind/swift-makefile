// swift-tools-version: 6.0
//
//  Package.swift
//  swift-makefile
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-24.
//  Copyright © 2026, all rights reserved.
//

import PackageDescription

// MARK: - Package

let package = Package(
  name: "swift-makefile",
  platforms: [
    .macOS(.v15)
  ],
  products: [
    .executable(name: "swift-mk-render", targets: ["SwiftMkRenderCLI"]),
    .executable(name: "swift-mk", targets: ["SwiftMkCLI"]),
    .executable(name: "swift-mk-maint", targets: ["SwiftMkMaint"]),
    .library(name: "SwiftMkCore", targets: ["SwiftMkCore"]),
    .library(name: "SwiftMkPipe", targets: ["SwiftMkPipe"]),
    .library(name: "SwiftMkRenderCore", targets: ["SwiftMkRenderCore"]),
    .library(name: "SwiftMkUpdate", targets: ["SwiftMkUpdate"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    .package(
      url: "https://github.com/open-telemetry/opentelemetry-swift-core.git", from: "2.4.1"),
    .package(url: "https://github.com/open-telemetry/opentelemetry-swift.git", from: "2.4.1"),
    .package(url: "https://github.com/grpc/grpc-swift.git", exact: "1.27.5"),
    // swift-index-store and XcodeProj are the libraries periphery uses. The
    // dead-code gate reuses them to verify the index covers every target
    // source before scanning. swift-index-store uses unsafeFlags to link
    // libIndexStore, so it must be pinned by revision, the same way periphery
    // pins it, not by a version range.
    .package(
      url: "https://github.com/ileitch/swift-index-store",
      revision: "ed1f232d33b8e03956af0f4206fbd30171a43138"),
    .package(url: "https://github.com/tuist/XcodeProj.git", "9.13.0"..<"10.0.0"),
    .package(url: "https://github.com/kylef/PathKit.git", from: "1.0.0"),
    .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "603.0.2"),
    // Already in the graph through grpc-swift and pinned in Package.resolved.
    // Declared here so the test target can run a local HTTP server, which is
    // what makes the fetch tests exercise real conditional requests.
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
  ],
  targets: [
    .target(
      name: "SwiftMkRenderCore"
    ),
    .target(
      name: "SwiftMkPipe"
    ),
    .executableTarget(
      name: "SwiftMkRenderCLI",
      dependencies: ["SwiftMkRenderCore"]
    ),
    .testTarget(
      name: "SwiftMkRenderCoreTests",
      dependencies: ["SwiftMkRenderCore"]
    ),
    .target(
      name: "SwiftMkUpdate",
      dependencies: ["SwiftMkPipe"]
    ),
    .target(
      name: "SwiftMkMaintCore",
      dependencies: [
        "SwiftMkUpdate",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
    .target(
      name: "SwiftCheckCore",
      dependencies: [
        .product(name: "SwiftParser", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
      ]
    ),
    .testTarget(
      name: "SwiftCheckCoreTests",
      dependencies: ["SwiftCheckCore"]
    ),
    .target(
      name: "SwiftMkCore",
      dependencies: [
        "SwiftCheckCore",
        "SwiftMkRenderCore",
        "SwiftMkPipe",
        .product(name: "OpenTelemetryApi", package: "opentelemetry-swift-core"),
        .product(name: "OpenTelemetrySdk", package: "opentelemetry-swift-core"),
        .product(name: "OpenTelemetryProtocolExporter", package: "opentelemetry-swift"),
        .product(name: "GRPC", package: "grpc-swift"),
        .product(
          name: "IndexStore", package: "swift-index-store", condition: .when(platforms: [.macOS])),
        .product(name: "XcodeProj", package: "XcodeProj"),
        .product(name: "PathKit", package: "PathKit"),
      ],
      // The compiler embeds the lint settings in the binary. swift-mk writes them
      // into `.make/` without reading a resource folder.
      resources: [
        .embedInCode("Resources/swiftlint.yml"),
        .embedInCode("Resources/swift-format.json"),
        .embedInCode("Resources/periphery.yml"),
        .embedInCode("Resources/osv-scanner.toml"),
        .embedInCode("Resources/mise.toml"),
        .embedInCode("Resources/pre-commit.sh"),
        .embedInCode("Resources/help.txt"),
        .embedInCode("Resources/swift.mk"),
        .embedInCode("../../bootstrap.mk"),
        .embedInCode("Resources/scaffold/Makefile.tmpl"),
        .embedInCode("Resources/scaffold/agents.md"),
        .embedInCode("Resources/scaffold/gitignore.tmpl"),
        .embedInCode("Resources/scaffold/local.xcconfig.example"),
        .embedInCode("Resources/scaffold/ci.yml"),
        .embedInCode("Resources/scaffold/release.yml"),
        .embedInCode("Resources/makecontract-stop.mk"),
      ]
    ),
    .executableTarget(
      name: "SwiftMkCLI",
      dependencies: [
        "SwiftMkCore",
        "SwiftMkMaintCore",
        "SwiftMkUpdate",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
    .executableTarget(
      name: "SwiftMkMaint",
      dependencies: [
        "SwiftMkMaintCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
    .testTarget(
      name: "SwiftMkCoreTests",
      dependencies: [
        "SwiftMkCore",
        "SwiftMkPipe",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
      ],
      exclude: ["Fixtures"]
    ),
    .testTarget(
      name: "SwiftMkPipeTests",
      dependencies: ["SwiftMkPipe"]
    ),
    .testTarget(
      name: "SwiftMkUpdateTests",
      dependencies: ["SwiftMkUpdate"]
    ),
    .testTarget(
      name: "SwiftMkMaintCoreTests",
      dependencies: [
        "SwiftMkMaintCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
  ]
)
