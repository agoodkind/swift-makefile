//
//  TargetMembership.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import PathKit
import XcodeProj

// MARK: - TargetMembership

/// Checks that each file's path and its build target agree about whether it is a test.
/// Lint selects its rules from the path, and tests have fewer rules.
public enum TargetMembership {
  public enum Problem: Equatable {
    case appCodeWithTestPath(file: String, target: String)
    case noTarget(file: String)
    case testWithAppPath(file: String, target: String)

    var message: String {
      switch self {
      case let .appCodeWithTestPath(file, target):
        return "\(file) has a test path but \(target) builds it into an app. "
          + "Move or rename the file."
      case let .testWithAppPath(file, target):
        return "\(file) is in the test target \(target) but does not have a test path. "
          + "Put it in a folder with a name that ends in Tests."
      case .noTarget(let file):
        return "\(file) is not in a build target. Add it to a target or delete it."
      }
    }
  }

  /// The targets that compile each file, by path.
  struct Targets {
    var app: [String: [String]] = [:]
    var tests: [String: [String]] = [:]

    mutating func add(_ file: String, target: String, isTest: Bool) {
      if isTest {
        tests[file, default: []].append(target)
      } else {
        app[file, default: []].append(target)
      }
    }
  }

  private enum ReadError: Error {
    case package(String)
  }

  private static let gateName = "lint-targets"
  private static let testTargetType = "test"

  /// A test file outside every target is not a problem, because lint does not apply
  /// the wrong rules to it. Test fixtures are an example.
  static func compare(
    files: LintFileList, appTargets: [String: [String]], testTargets: [String: [String]]
  ) -> [Problem] {
    let tests = Set(files.tests)
    return (files.app + files.tests).sorted().compactMap { file in
      if tests.contains(file) {
        return appTargets[file]?.min().map { target in
          .appCodeWithTestPath(file: file, target: target)
        }
      }
      if appTargets[file] != nil {
        return nil
      }
      guard let target = testTargets[file]?.min() else {
        return .noTarget(file: file)
      }
      return .testWithAppPath(file: file, target: target)
    }
  }

  @discardableResult
  public static func run(context: PathContext) -> Bool {
    Output.debug("\(gateName): comparing file paths with build targets")
    guard Lint.ensureGenerated() else {
      return fail(["The project could not be generated."])
    }
    return inspect(context: context)
  }

  static func inspect(context: PathContext) -> Bool {
    guard let listed = LintFileList.selected(context: context) else {
      return fail([])
    }
    let directory = PathContext(pwd: context.pwd, cwd: context.pwd)
    var paths: [String: String] = [:]
    for file in listed.all(excluding: "LINT_TARGETS_EXCLUDE_PATHS")
    where !DeadcodeCoverageCompleteness.isManifestOrConfig(file) {
      let absolute = DeadcodeCoverageCompleteness.absolute(file, in: directory)
      if !DeadcodeCoverageCompleteness.isShebangScript(absolute) {
        paths[IndexCompleteness.standardize(absolute)] = file
      }
    }
    var targets = Targets()
    do {
      try addPackageTargets(to: &targets, paths: paths, context: directory)
      try addXcodeTargets(to: &targets, paths: paths)
    } catch {
      return fail(["The build targets could not be read: \(error)"])
    }
    let checked = Set(paths.values)
    let files = LintFileList(
      app: listed.app.filter(checked.contains), tests: listed.tests.filter(checked.contains))
    let problems = compare(files: files, appTargets: targets.app, testTargets: targets.tests)
    guard problems.isEmpty else {
      return fail(problems.map(\.message))
    }
    Output.log("\(gateName): OK")
    return true
  }

  private static func fail(_ messages: [String]) -> Bool {
    Output.log("\(gateName): FAILED")
    for message in messages {
      Output.log("  \(message)")
    }
    Baseline.recordFailedGate(gateName)
    return false
  }

  // MARK: Packages

  private static func addPackageTargets(
    to targets: inout Targets, paths: [String: String], context: PathContext
  ) throws {
    var packages = DeadcodeCoverageCompleteness.nestedPackageRoots(context: context)
      .filter { root in
        paths.keys.contains { DeadcodeCoverageCompleteness.isUnder($0, anyOf: [root]) }
      }
    if FileManager.default.fileExists(atPath: context.pwd + "Package.swift") {
      packages.append(IndexCompleteness.standardize(context.pwd))
    }
    try readPackages(
      packages, root: IndexCompleteness.standardize(context.pwd), targets: &targets, paths: paths
    ) { package in
      SwiftPM.describePackageJSON(SwiftPM.Request(packagePath: package))
    }
  }

  static func readPackages(
    _ initial: [String],
    root: String,
    targets: inout Targets,
    paths: [String: String],
    describe: (String) -> String?
  ) throws {
    var packages = initial
    var visited: Set<String> = []
    while let package = packages.popLast() {
      guard visited.insert(package).inserted else { continue }
      guard let json = describe(package) else {
        throw ReadError.package(package)
      }
      let description = try JSONDecoder().decode(
        PackageDescription.self, from: DeadcodeScan.jsonData(json))
      // A generated local package can compile symlinks to files that Git tracks.
      for dependency in description.dependencies ?? [] where dependency.type == "fileSystem" {
        guard let path = dependency.path else { continue }
        let local = IndexCompleteness.standardize(path)
        if DeadcodeCoverageCompleteness.isUnder(local, anyOf: [root]),
          !DeadcodeCoverageCompleteness.isUnder(local, anyOf: [root + "/Tuist"])
        {
          packages.append(local)
        }
      }
      for target in description.targets {
        let folder = URL(fileURLWithPath: package).appendingPathComponent(target.path ?? "")
        for source in target.sources ?? [] {
          let path = IndexCompleteness.standardize(folder.appendingPathComponent(source).path)
          if let file = paths[path] {
            targets.add(file, target: target.name, isTest: target.type == testTargetType)
          }
        }
      }
    }
  }

  // MARK: Xcode

  private static func addXcodeTargets(
    to targets: inout Targets, paths: [String: String]
  ) throws {
    guard let container = DeadcodeScan.onDiskProject() else {
      return
    }
    let root = FileManager.default.currentDirectoryPath + "/" + container.path
    var projects = [root]
    if container.isWorkspace {
      projects = try IndexCompleteness.xcodeProjectPaths(inWorkspace: root)
    }
    for path in projects where !IndexCompleteness.isVendoredDependencySource(path) {
      let project = try XcodeProj(path: Path(path))
      let sourceRoot = (path as NSString).deletingLastPathComponent
      for target in project.pbxproj.nativeTargets {
        let isTest = IndexCompleteness.isTestTarget(target)
        var sources = Set(
          CiChanged.resolvedPaths(try target.sourcesBuildPhase()?.files, sourceRoot: sourceRoot))
        sources.formUnion(
          try folderSources(of: target, sourceRoot: sourceRoot, paths: Set(paths.keys)))
        for source in sources {
          if let file = paths[source] {
            targets.add(file, target: target.name, isTest: isTest)
          }
        }
      }
    }
  }

  /// Lists the files in folders that Xcode adds to a target as a whole. The target can
  /// exclude individual files.
  private static func folderSources(
    of target: PBXNativeTarget, sourceRoot: String, paths: Set<String>
  ) throws -> Set<String> {
    var sources: Set<String> = []
    for folder in target.fileSystemSynchronizedGroups ?? [] {
      guard let fullPath = try folder.fullPath(sourceRoot: sourceRoot) else {
        continue
      }
      let root = IndexCompleteness.standardize(fullPath)
      let excluded = (folder.exceptions ?? [])
        .compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
        .filter { $0.target?.name == target.name }
        .flatMap { $0.membershipExceptions ?? [] }
        .map { root + "/" + $0 }
      sources.formUnion(
        paths.filter { path in
          DeadcodeCoverageCompleteness.isUnder(path, anyOf: [root])
            && !DeadcodeCoverageCompleteness.isUnder(path, anyOf: excluded)
        })
    }
    return sources
  }
}
