//
//  SourceDigest.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-14.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - SourceDigest

enum SourceDigest {
  static let sourceExtensions: Set<String> = ["swift", "mk", "h", "m", "c", "metal"]

  /// `.derived-data` is the default DerivedData path of the engine. Excluding it
  /// keeps the Swift files a build generates under DerivedSources out of the digest.
  /// Keep this set equal to the prune list of the freshness inputs in swift-build.mk.
  static let digestExcludedDirectories: Set<String> = [
    ".git", ".build", ".make", ".derived-data", "DerivedData", "Derived",
    "Products", "SourcePackages", "node_modules", ".swiftpm", "build", ".tuist",
    "Pods",
  ]

  /// The walk order is unspecified; a caller sorts its own entries. Returns false
  /// when the enumerator cannot be created, and the caller then returns "empty".
  @discardableResult
  static func forEachTrackedSource(
    context: PathContext,
    _ body: (_ relativePath: String, _ url: URL) -> Void
  ) -> Bool {
    let root = URL(fileURLWithPath: context.cwd, isDirectory: true)
    let rootPath = root.standardizedFileURL.path
    let manager = FileManager.default
    guard
      let enumerator = manager.enumerator(
        at: root,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles])
    else {
      return false
    }
    for case let item as URL in enumerator {
      var isDirectory = false
      do {
        isDirectory = try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false
      } catch {
        // After a directory metadata error, sourceExtensions filters the entry.
        Output.warning("source-digest: could not stat \(item.path) for directory check: \(error)")
      }
      if isDirectory {
        if digestExcludedDirectories.contains(item.lastPathComponent) {
          enumerator.skipDescendants()
        }
        continue
      }
      guard sourceExtensions.contains(item.pathExtension) else {
        continue
      }
      let path = item.standardizedFileURL.path
      let relative =
        path.hasPrefix(rootPath + "/")
        ? String(path.dropFirst(rootPath.count + 1)) : path
      body(relative, item)
    }
    return true
  }

  /// The digest uses relative paths, sizes, and modification times without reading
  /// file contents. The directory walk does not query Git tracking status.
  static func sourceDigest(context: PathContext) -> String {
    var entries: [String] = []
    let started = forEachTrackedSource(context: context) { relative, url in
      let values: URLResourceValues?
      do {
        values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
      } catch {
        // An unreadable file adds an entry with size 0 and time 0.
        Output.warning("source-digest: skipping unreadable source \(url.path): \(error)")
        values = nil
      }
      let size = values?.fileSize ?? 0
      let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
      entries.append("\(relative)\u{0}\(size)\u{0}\(mtime)")
    }
    guard started else {
      return "empty"
    }
    entries.sort()
    return fnv1aHex(entries.joined(separator: "\n"))
  }

  static let fnv1aOffsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325

  static let fnv1aPrime: UInt64 = 0x0000_0100_0000_01b3

  /// FNV-1a is not a cryptographic hash. The digest is not a security boundary.
  static func fnv1aHex(_ text: String) -> String {
    var hash = fnv1aOffsetBasis
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* fnv1aPrime
    }
    return String(format: "%016llx", hash)
  }

  /// An open or read failure returns "unreadable", which cannot equal a hex digest.
  static func fnv1aHexOfFile(at url: URL) -> String {
    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: url)
    } catch {
      return "unreadable"
    }
    defer {
      do {
        try handle.close()
      } catch {
        Output.warning("source-digest: could not close \(url.path): \(error)")
      }
    }
    var hash = fnv1aOffsetBasis
    while true {
      let chunk: Data?
      do {
        chunk = try handle.read(upToCount: fileDigestChunkBytes)
      } catch {
        return "unreadable"
      }
      guard let chunk, !chunk.isEmpty else {
        break
      }
      for byte in chunk {
        hash ^= UInt64(byte)
        hash = hash &* fnv1aPrime
      }
    }
    return String(format: "%016llx", hash)
  }

  static let fileDigestChunkBytes = 1 << 16
}
