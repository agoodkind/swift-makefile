//
//  SourceDigestTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-14.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - SourceDigestTests

enum SourceDigestTests {}

// MARK: digest

@Test
func fnv1aHexIsDeterministic() {
  let first = SourceDigest.fnv1aHex("hello")
  let second = SourceDigest.fnv1aHex("hello")
  #expect(first == second)
}

@Test
func fnv1aHexSeparatesDistinctInput() {
  #expect(SourceDigest.fnv1aHex("a") != SourceDigest.fnv1aHex("b"))
}

@Test
func fnv1aHexEmptyIsOffsetBasis() {
  // The FNV-1a empty digest is the offset basis, a fixed value.
  #expect(SourceDigest.fnv1aHex("") == "cbf29ce484222325")
}

@Test
func sourceDigestIsDeterministicForUnchangedTree() {
  let context = makeTemporarySourceTree(files: ["A.swift": "let a = 1\n"])
  defer { removeTree(context) }
  let first = SourceDigest.sourceDigest(context: context)
  let second = SourceDigest.sourceDigest(context: context)
  #expect(first == second)
}

@Test
func sourceDigestChangesWhenASourceIsAdded() {
  let context = makeTemporarySourceTree(files: ["A.swift": "let a = 1\n"])
  defer { removeTree(context) }
  let before = SourceDigest.sourceDigest(context: context)
  let added = URL(fileURLWithPath: context.cwd).appendingPathComponent("B.swift")
  do {
    try "let b = 2\n".write(to: added, atomically: true, encoding: .utf8)
  } catch {
    Output.error("test: could not write added source: \(error)")
  }
  #expect(SourceDigest.sourceDigest(context: context) != before)
}

// MARK: helpers

private func makeTemporarySourceTree(files: [String: String]) -> PathContext {
  let root = NSTemporaryDirectory() + "source-digest-tree-" + UUID().uuidString + "/"
  do {
    try FileManager.default.createDirectory(
      atPath: root, withIntermediateDirectories: true)
    for (name, body) in files {
      try body.write(toFile: root + name, atomically: true, encoding: .utf8)
    }
  } catch {
    Output.error("test: could not build temporary source tree: \(error)")
  }
  return PathContext(pwd: root, cwd: root)
}

private func removeTree(_ context: PathContext) {
  do {
    try FileManager.default.removeItem(atPath: context.cwd)
  } catch {
    Output.error("test: temporary tree cleanup failed: \(error)")
  }
}
