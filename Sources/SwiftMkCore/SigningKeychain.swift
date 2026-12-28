//
//  SigningKeychain.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

#if os(macOS)
  import CryptoKit
  import Foundation
  import Security

  // MARK: - SigningKeychain

  public enum SigningKeychain {
    public struct Installation {
      let path: String
      let searchList: String
      let selected: String
      let hashes: [String]

      public var outputs: String {
        "keychain=\(path)\nsearch-list=\(searchList)\nidentity-sha1=\(selected)\n"
          + "identity-sha1s=\(hashes.joined(separator: " "))\n"
      }
    }

    struct Identity: Equatable {
      let name: String
      let fingerprint: String
    }

    typealias Failure = CIWorkflowSupport.Failure
    typealias Command = ([String]) throws -> Void

    private static let systemKeychain = "/Library/Keychains/System.keychain"
    private static let listCommand = ["list-keychains", "-d", "user"]
    private static let timeout = "21600"
    private static let slugLimit = 80
    private static let hashLength = 12

    public static func install(
      identityName: String, environment: [String: String]
    ) throws -> Installation {
      guard !identityName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw Failure("Set --identity-name to the certificate common name.")
      }
      guard let encoded = environment["APPLE_DEVELOPER_ID_P12_BASE64"],
        let data = Data(base64Encoded: encoded.filter { !$0.isWhitespace }), !data.isEmpty
      else { throw Failure("Set APPLE_DEVELOPER_ID_P12_BASE64 to a base64 PKCS #12 file.") }
      guard let archivePhrase = environment["APPLE_DEVELOPER_ID_P12_PASSWORD"] else {
        throw Failure("Set APPLE_DEVELOPER_ID_P12_PASSWORD.")
      }
      let home = try directory("HOME", in: environment)
      let temporary = try directory("RUNNER_TEMP", in: environment)
      let searchList = temporary.appendingPathComponent("swift-mk-search." + UUID().uuidString)
      let path = keychainPath(home: home.path, runner: environment["RUNNER_NAME"] ?? "runner")
      let keychains = URL(fileURLWithPath: path).deletingLastPathComponent()
      try FileManager.default.createDirectory(at: keychains, withIntermediateDirectories: true)
      let identitiesInFile = try identities(data: data, archivePhrase: archivePhrase)
      let selected = try select(identityName, in: identitiesInFile)
      let previous = try security(listCommand)
      let original = entries(previous, excluding: path)
      Output.debug("signing-import: creating the runner keychain")
      if FileManager.default.fileExists(atPath: path) {
        try security(["delete-keychain", path])
      }
      let unlockCode = UUID().uuidString
      let keychain = try create(path: path, unlockCode: unlockCode)
      do {
        try populate(
          keychain, path: path, data: data, archivePhrase: archivePhrase, unlockCode: unlockCode)
        let valid = try security(["find-identity", "-v", "-p", "codesigning", path])
        guard valid.split(whereSeparator: \.isWhitespace).contains(Substring(selected)) else {
          throw Failure("The selected certificate cannot sign code. Valid identities:\n\(valid)")
        }
        let list = environment["GITHUB_ACTIONS"] == "true" ? [path, systemKeychain] : original
        try security(listCommand + ["-s"] + list)
        try Data(previous.utf8).write(to: searchList, options: .withoutOverwriting)
        let hashes = identitiesInFile.map(\.fingerprint).sorted()
        return Installation(
          path: path, searchList: searchList.path, selected: selected, hashes: hashes)
      } catch {
        do {
          try cleanup(keychain: path, restoring: original) { try security($0) }
        } catch {
          Output.error("\(error)")
        }
        throw error
      }
    }

    static func keychainPath(home: String, runner: String) -> String {
      let slug = runner.replacing(/[^A-Za-z0-9_.]/, with: "_").prefix(slugLimit)
      let digest = SHA256.hash(data: Data(runner.utf8)).map { String(format: "%02x", $0) }.joined()
      let name = "swift_mk_signing_\(slug)_\(digest.prefix(hashLength)).keychain-db"
      return URL(fileURLWithPath: home).appendingPathComponent("Library/Keychains/" + name).path
    }

    static func select(_ name: String, in identities: [Identity]) throws -> String {
      let matches = identities.filter { $0.name == name }
      guard matches.count == 1, let identity = matches.first else {
        throw Failure(
          "Expected one certificate named \(name), found \(matches.count). "
            + "Imported names: \(identities.map(\.name).joined(separator: ", ")).")
      }
      return identity.fingerprint
    }
  }

  // MARK: - Security framework

  extension SigningKeychain {
    private static func check(_ status: OSStatus, _ operation: String) throws {
      guard status != errSecSuccess else { return }
      let detail = SecCopyErrorMessageString(status, nil) as String? ?? "Unknown Security error"
      throw Failure("\(operation) failed with status \(status): \(detail)")
    }

    /// Decode in memory before replacing any files. A malformed certificate or ambiguous
    /// identity must leave the runner's current signing setup intact.
    static func identities(data: Data, archivePhrase: String) throws -> [Identity] {
      let options: NSDictionary = [
        kSecImportExportPassphrase as String: archivePhrase,
        kSecImportToMemoryOnly: true,
      ]
      var items: CFArray?
      try check(SecPKCS12Import(data as CFData, options as CFDictionary, &items), "Read PKCS #12")
      guard let rows = items as? [NSDictionary] else {
        throw Failure("The PKCS #12 file did not contain any identities.")
      }
      var identities: [Identity] = []
      for row in rows where row[kSecImportItemIdentity] != nil {
        guard let chain = row[kSecImportItemCertChain] as? [SecCertificate],
          let leaf = chain.first
        else { throw Failure("A signing identity lacks its certificate.") }
        var commonName: CFString?
        try check(SecCertificateCopyCommonName(leaf, &commonName), "Read certificate name")
        guard let name = commonName as String? else {
          throw Failure("A signing certificate lacks a common name.")
        }
        // codesign uses the certificate's SHA-1 fingerprint as the identity identifier.
        let digest = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data)
        let fingerprint = digest.map { String(format: "%02X", $0) }.joined()
        identities.append(Identity(name: name, fingerprint: fingerprint))
      }
      return identities
    }

    private static func create(path: String, unlockCode: String) throws -> SecKeychain {
      var keychain: SecKeychain?
      let name = String(path.dropLast("-db".count))
      let status = unlockCode.withCString { bytes in
        SecKeychainCreate(name, UInt32(unlockCode.utf8.count), bytes, false, nil, &keychain)
      }
      try check(status, "Create keychain \(name)")
      guard let keychain else { throw Failure("Security did not return the new keychain.") }
      return keychain
    }

    private static func populate(
      _ keychain: SecKeychain, path: String, data: Data, archivePhrase: String, unlockCode: String
    ) throws {
      Output.debug("signing-import: importing signing identities")
      try security(["set-keychain-settings", "-lut", timeout, path])
      let status = unlockCode.withCString { bytes in
        SecKeychainUnlock(keychain, UInt32(unlockCode.utf8.count), bytes, true)
      }
      try check(status, "Unlock signing keychain")
      var application: SecTrustedApplication?
      try check(
        SecTrustedApplicationCreateFromPath("/usr/bin/codesign", &application),
        "Authorize codesign")
      guard let application else { throw Failure("Cannot authorize codesign.") }
      var access: SecAccess?
      try check(
        SecAccessCreate("swift-mk signing" as CFString, [application] as CFArray, &access),
        "Create signing access list")
      guard let access else { throw Failure("Cannot create a signing access list.") }
      let options: NSDictionary = [
        kSecImportExportPassphrase as String: archivePhrase,
        kSecImportExportKeychain: keychain,
        kSecImportExportAccess: access,
      ]
      var imported: CFArray?
      try check(
        SecPKCS12Import(data as CFData, options as CFDictionary, &imported),
        "Import PKCS #12")
      let partitions = "apple-tool:,apple:,codesign:"
      try security(
        ["set-key-partition-list", "-S", partitions, "-s", "-k", unlockCode, path],
        redacting: unlockCode)
    }

    @discardableResult
    private static func security(_ args: [String], redacting key: String? = nil) throws -> String {
      Output.debug("signing: running the keychain utility")
      return try CIWorkflowSupport().run("/usr/bin/security", args, redacting: key)
    }

    private static func directory(_ key: String, in environment: [String: String]) throws -> URL {
      guard let path = environment[key], path.hasPrefix("/"), !path.contains(where: \.isNewline)
      else { throw Failure("Set \(key) to an absolute directory.") }
      return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func entries(_ list: String, excluding path: String) -> [String] {
      let delimiters = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\""))
      let paths = list.split(separator: "\n").map { $0.trimmingCharacters(in: delimiters) }
      return paths.filter { !$0.isEmpty && $0 != path }
    }

    public static func cleanup(keychain: String, searchList: String) throws {
      let env = ProcessInfo.processInfo.environment
      try cleanup(keychain: keychain, searchList: searchList, environment: env) { try security($0) }
    }

    static func cleanup(
      keychain: String, searchList: String, environment: [String: String], run: Command
    ) throws {
      let home = try directory("HOME", in: environment)
      let temporary = try directory("RUNNER_TEMP", in: environment)
      let name = URL(fileURLWithPath: keychain).lastPathComponent
      let relative = "Library/Keychains/" + name
      let list = URL(fileURLWithPath: searchList)
      guard keychain == home.appendingPathComponent(relative).path,
        name.wholeMatch(of: /swift_mk_signing_[A-Za-z0-9_.-]+\.keychain-db/) != nil,
        URL(fileURLWithPath: keychain).resolvingSymlinksInPath().path
          == home.resolvingSymlinksInPath().appendingPathComponent(relative).path
      else { throw Failure("Refusing to delete an unexpected keychain path.") }
      guard list.lastPathComponent.hasPrefix("swift-mk-search."),
        searchList == temporary.appendingPathComponent(list.lastPathComponent).path,
        try FileManager.default.attributesOfItem(atPath: searchList)[.type] as? FileAttributeType
          == .typeRegular
      else { throw Failure("Check the saved search list path.") }
      Output.debug("signing: restoring the user keychain search list")
      let previous = try String(contentsOf: list, encoding: .utf8)
      try cleanup(keychain: keychain, restoring: entries(previous, excluding: keychain), run: run)
      try FileManager.default.removeItem(at: list)
    }

    private static func cleanup(keychain: String, restoring paths: [String], run: Command) throws {
      let deletion = Result { try run(["delete-keychain", keychain]) }
      try run(listCommand + ["-s"] + paths)
      try deletion.get()
    }
  }
#endif
