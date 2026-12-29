//
//  SigningKeychainTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

#if os(macOS)
  import Foundation
  import Testing

  @testable import SwiftMkCore

  // MARK: - SigningKeychainTests

  enum SigningKeychainTests {
    private static func runFixtureTool(
      _ executable: String,
      _ arguments: [String],
      environment: [String: String] = [:],
      redacting secrets: [String] = []
    ) throws {
      let result = Shell.run(executable, arguments, environment: environment)
      var output = result.combined
      for secret in secrets where !secret.isEmpty {
        output = output.replacingOccurrences(of: secret, with: "[redacted]")
      }
      try #require(result.status == 0, "\(executable) exited \(result.status): \(output)")
    }

    @Test
    static func selectsAnExactNameInATwoIdentityArchive() throws {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "swift-mk signing " + UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { removeTemporary(directory.path) }
      let keychain = directory.appendingPathComponent("fixture.keychain-db")
      let keychainPhrase = UUID().uuidString
      let archive = directory.appendingPathComponent("identities.p12")
      let phrase = UUID().uuidString
      let names = ["Swift Test", "Swift Test Release"]
      let secrets = [phrase, keychainPhrase]
      try runFixtureTool(
        "/usr/bin/security", ["create-keychain", "-p", keychainPhrase, keychain.path],
        redacting: secrets)
      defer { _ = Shell.run("/usr/bin/security", ["delete-keychain", keychain.path]) }
      try runFixtureTool(
        "/usr/bin/security", ["unlock-keychain", "-p", keychainPhrase, keychain.path],
        redacting: secrets)
      for (index, name) in names.enumerated() {
        let key = directory.appendingPathComponent("identity-\(index).key")
        let cert = directory.appendingPathComponent("identity-\(index).crt")
        let single = directory.appendingPathComponent("identity-\(index).p12")
        try runFixtureTool(
          "/usr/bin/openssl",
          [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", key.path, "-out", cert.path, "-days", "1", "-subj", "/CN=" + name,
          ],
          redacting: secrets)
        try runFixtureTool(
          "/usr/bin/openssl",
          [
            "pkcs12", "-export", "-inkey", key.path, "-in", cert.path,
            "-out", single.path, "-passout", "env:FIXTURE_PASS",
          ],
          environment: ["FIXTURE_PASS": phrase],
          redacting: secrets)
        try runFixtureTool(
          "/usr/bin/security",
          ["import", single.path, "-k", keychain.path, "-P", phrase, "-A"],
          redacting: secrets)
      }
      try runFixtureTool(
        "/usr/bin/security",
        [
          "export", "-k", keychain.path, "-t", "identities", "-f", "pkcs12",
          "-P", phrase, "-o", archive.path,
        ],
        redacting: secrets)

      let data = try Data(contentsOf: archive)
      let identities = try SigningKeychain.identities(data: data, archivePhrase: phrase)
      #expect(identities.map(\.name).sorted() == names)
      let hashes = try names.map { try SigningKeychain.select($0, in: identities) }
      #expect(Set(hashes).count == 2)
      #expect(hashes.allSatisfy { $0.wholeMatch(of: /[0-9A-F]{40}/) != nil })
      #expect(throws: SigningKeychain.Failure.self) {
        try SigningKeychain.select("Swift", in: identities)
      }
      #expect(throws: SigningKeychain.Failure.self) {
        try SigningKeychain.select(names[0], in: identities + identities)
      }
      #expect(throws: SigningKeychain.Failure.self) {
        try SigningKeychain.identities(data: data, archivePhrase: UUID().uuidString)
      }
    }

    @Test
    static func separatesRunnerNamesThatHaveTheSameSlug() {
      let home = "/Users/Test Runner"
      let one = SigningKeychain.keychainPath(home: home, runner: "pool/1")
      let two = SigningKeychain.keychainPath(home: home, runner: "pool-1")
      #expect(one.hasPrefix(home + "/Library/Keychains/swift_mk_signing_pool_1_"))
      #expect(one.hasSuffix(".keychain-db"))
      #expect(one != two)
      #expect(one == SigningKeychain.keychainPath(home: home, runner: "pool/1"))
    }

    private static func makeHome() throws -> URL {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      let keychains = directory.appendingPathComponent("Library/Keychains")
      try FileManager.default.createDirectory(at: keychains, withIntermediateDirectories: true)
      return directory.resolvingSymlinksInPath()
    }

    @Test
    static func rejectsUnexpectedSigningPathsBeforeDeletion() throws {
      let directory = try makeHome()
      defer { removeTemporary(directory.path) }
      let list = directory.appendingPathComponent("swift-mk-search.test")
      try Data().write(to: list)
      let environment = ["HOME": directory.path, "RUNNER_TEMP": directory.path]
      let valid = SigningKeychain.keychainPath(home: directory.path, runner: "pool")
      try Data().write(to: URL(fileURLWithPath: valid))
      let outside = directory.appendingPathComponent("swift_mk_signing_other.keychain-db")
      try Data().write(to: outside)
      let alias = SigningKeychain.keychainPath(home: directory.path, runner: "alias")
      try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: outside.path)
      let link = directory.appendingPathComponent("swift-mk-search.link")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: list)
      let cases = [(outside.path, list.path), (valid, link.path), (alias, list.path)]
      for (keychain, searchList) in cases {
        #expect(throws: SigningKeychain.Failure.self) {
          try SigningKeychain.cleanup(
            keychain: keychain, searchList: searchList, environment: environment
          ) { _ in
            Issue.record("Cleanup ran security with an unexpected path.")
          }
        }
      }
    }

    @Test(arguments: [false, true])
    static func restoresPriorSearchListEvenIfDeletionFails(deletionFails: Bool) throws {
      let directory = try makeHome()
      defer { removeTemporary(directory.path) }
      let environment = ["HOME": directory.path, "RUNNER_TEMP": directory.path]
      let path = SigningKeychain.keychainPath(home: directory.path, runner: "pool")
      try Data().write(to: URL(fileURLWithPath: path))
      let list = directory.appendingPathComponent("swift-mk-search.test")
      let login = "/Users/Test Runner/Library/Keychains/login.keychain-db"
      let system = "/Library/Keychains/System.keychain"
      let previous = "    \"\(login)\"\n    \"\(path)\"\n    \"\(system)\"\n"
      try Data(previous.utf8).write(to: list)
      var commands: [[String]] = []
      do {
        try SigningKeychain.cleanup(keychain: path, searchList: list.path, environment: environment)
        { arguments in
          commands.append(arguments)
          if deletionFails, arguments.first == "delete-keychain" {
            throw SigningKeychain.Failure("Cannot delete the keychain.")
          }
        }
        #expect(!deletionFails)
        #expect(!FileManager.default.fileExists(atPath: list.path))
      } catch is SigningKeychain.Failure {
        #expect(deletionFails)
      }
      #expect(
        commands == [
          ["delete-keychain", path],
          ["list-keychains", "-d", "user", "-s", login, system],
        ])
    }
  }
#endif
