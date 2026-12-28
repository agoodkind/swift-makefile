//
//  LintSourceSet.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - LintSourceSet

/// Git supplies tracked files and unignored local sources. Outside a checkout,
/// lint scans the working directory.
public enum LintSourceSet {
  /// Project manifests linted alongside `.swift` sources.
  static let manifestNames: [String] = [
    "Package.swift", "Project.swift", "Workspace.swift", "project.yml",
  ]

  /// Exclude build output, package checkouts and Git metadata from the directory scan.
  static let excludedDirectories: Set<String> = [
    ".git", ".build", ".make", "DerivedData", "Derived", "Products",
    "SourcePackages", "node_modules", ".swiftpm", "build", ".tuist", "Pods",
  ]

  /// Return source paths relative to the working directory.
  public static func resolve(context: PathContext = .current()) -> [String] {
    let root = rootPath(context)
    let discovered = gitTrackedAndUntracked(root: root) ?? filesystemWalk(root: root)
    return Array(Set(discovered)).sorted()
  }

  static func rootPath(_ context: PathContext) -> String {
    context.cwd.hasSuffix("/") ? String(context.cwd.dropLast()) : context.cwd
  }

  // MARK: Git discovery

  /// Git separates paths with NUL bytes to preserve spaces.
  static func gitTrackedAndUntracked(root: String) -> [String]? {
    Output.debug("lint: discovering owned source set via git ls-files in \(root)")
    let result = Shell.run(
      "git",
      [
        "-C", root, "ls-files", "--cached", "--others", "--exclude-standard", "-z",
        "--", "*.swift",
      ] + manifestNames)
    guard result.status == 0 else {
      Output.warning(
        "lint: git ls-files exited \(result.status). Scanning \(root).\n\(result.combined)")
      return nil
    }
    let paths =
      result.stdout
      .split(separator: "\u{0}", omittingEmptySubsequences: true)
      .map(String.init)
    // Git lists a deleted or renamed file until someone stages the change.
    let base = URL(fileURLWithPath: root, isDirectory: true)
    return paths.filter { path in
      isSwiftOrManifest(path)
        && FileManager.default.fileExists(atPath: base.appendingPathComponent(path).path)
    }
  }

  // MARK: Filesystem fallback

  /// Walk `root` for `.swift` files and manifests when git is unavailable, skipping
  /// build output and vendored checkouts.
  static func filesystemWalk(root rootDirectory: String) -> [String] {
    let manager = FileManager.default
    let root = URL(fileURLWithPath: rootDirectory, isDirectory: true)
    let rootPath = root.standardizedFileURL.path
    guard
      let enumerator = manager.enumerator(
        at: root,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [])
    else {
      return []
    }
    var paths: [String] = []
    for case let item as URL in enumerator {
      let isDirectory: Bool
      do {
        isDirectory = try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false
      } catch {
        Output.warning("lint: could not stat \(item.path): \(error)")
        isDirectory = false
      }
      if isDirectory {
        if excludedDirectories.contains(item.lastPathComponent) {
          enumerator.skipDescendants()
        }
        continue
      }
      guard isSwiftOrManifest(item.lastPathComponent) else {
        continue
      }
      let absolute = item.standardizedFileURL.path
      if absolute.hasPrefix(rootPath + "/") {
        paths.append(String(absolute.dropFirst(rootPath.count + 1)))
      } else {
        paths.append(absolute)
      }
    }
    return paths
  }

  static func isSwiftOrManifest(_ path: String) -> Bool {
    if path.hasSuffix(".swift") {
      return true
    }
    let name = (path as NSString).lastPathComponent
    return manifestNames.contains(name)
  }
}
