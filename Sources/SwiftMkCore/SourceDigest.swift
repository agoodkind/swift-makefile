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
  static let digestExcludedDirectories: Set<String> = [
    ".git", ".build", ".make", ".derived-data", "DerivedData", "Derived",
    "Products", "SourcePackages", "node_modules", ".swiftpm", "build", ".tuist",
    "Pods",
  ]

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
