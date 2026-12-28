//
//  SourceDigestTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-14.
//  Copyright © 2026, all rights reserved.
//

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
