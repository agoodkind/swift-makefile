//
//  CIProof.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
#if canImport(Security)
  import Security
  import Synchronization
#endif

// MARK: - CIProof

/// Only a signed GitHub Actions token for this repository and run permits a build to skip lint.
public struct CIProof: Sendable {
  var fetch: @Sendable (URLRequest) -> Data?
  var now: @Sendable () -> Date

  public static let live = CIProof(fetch: requestData) { Date() }

  public func isValid(environment: [String: String]) -> Bool {
    #if canImport(Security)
      guard environment["GITHUB_ACTIONS"] == "true",
        let repository = environment["GITHUB_REPOSITORY"], !repository.isEmpty,
        let run = environment["GITHUB_RUN_ID"], !run.isEmpty,
        let request = Self.tokenRequest(environment),
        let data = fetch(request)
      else { return false }
      do {
        let token = try JSONDecoder().decode(Response.self, from: data)
        return try verify(token.value, repository: repository, run: run)
      } catch {
        Output.debug("build: GitHub returned an invalid identity response. Running lint.")
        return false
      }
    #else
      return false
    #endif
  }

  private static func requestData(_ request: URLRequest) -> Data? {
    #if canImport(Security)
      Output.debug("build: requesting GitHub identity verification data")
      let success = 200
      let response = Mutex<Data?>(nil)
      let completed = DispatchSemaphore(value: 0)
      let session = URLSession(configuration: .ephemeral)
      let task = session.dataTask(with: request) { data, result, error in
        defer { completed.signal() }
        if (error as? URLError)?.code == .timedOut {
          Output.debug("build: GitHub request timed out. Running lint.")
          return
        }
        if let error {
          let failure = error as NSError
          Output.debug("build: GitHub transport error \(failure.domain) \(failure.code)")
          return
        }
        guard let http = result as? HTTPURLResponse else {
          Output.debug("build: GitHub did not return an HTTP response.")
          return
        }
        guard http.statusCode == success else {
          Output.debug("build: GitHub returned HTTP \(http.statusCode). Running lint.")
          return
        }
        response.withLock { $0 = data }
      }
      defer { session.invalidateAndCancel() }
      task.resume()
      guard completed.wait(timeout: .now() + request.timeoutInterval) == .success else {
        Output.debug("build: GitHub request timed out after \(request.timeoutInterval) seconds.")
        return nil
      }
      return response.withLock { $0 }
    #else
      return nil
    #endif
  }
}

#if canImport(Security)
  // MARK: - GitHub identity

  extension CIProof {
    private static let issuer = "https://token.actions.githubusercontent.com"
    private static let audience = "goodkind.io/swift-makefile/ci-build"
    private static let timeout: TimeInterval = 5
    private static let allowance: TimeInterval = 30
    private static let algorithm = "RS256"
    private static let segmentCount = 3

    private struct Response: Decodable {
      let value: String
    }

    private struct Header: Decodable {
      let alg: String
      let kid: String
    }

    private struct Claims: Decodable {
      let iss: String
      let aud: Audience
      let repository: String
      let runId: String
      let exp: Int
      let nbf: Int?
      let iat: Int?
    }

    private struct Audience: Decodable {
      let values: [String]

      init(from decoder: Decoder) throws {
        values = try Self.read(decoder.singleValueContainer())
      }

      private static func read(_ container: SingleValueDecodingContainer) throws -> [String] {
        do {
          return [try container.decode(String.self)]
        } catch DecodingError.typeMismatch {
          return try container.decode([String].self)
        }
      }
    }

    private static func tokenRequest(_ environment: [String: String]) -> URLRequest? {
      guard let raw = environment["ACTIONS_ID_TOKEN_REQUEST_URL"],
        var components = URLComponents(string: raw), components.scheme == "https",
        components.host != nil,
        let bearer = environment["ACTIONS_ID_TOKEN_REQUEST_TOKEN"], !bearer.isEmpty
      else { return nil }
      var items = (components.queryItems ?? []).filter { $0.name != "audience" }
      items.append(URLQueryItem(name: "audience", value: audience))
      components.queryItems = items
      guard let url = components.url else { return nil }
      var request = URLRequest(url: url, timeoutInterval: timeout)
      request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      return request
    }

    private func verify(_ token: String, repository: String, run: String) throws -> Bool {
      let parts = token.split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count == Self.segmentCount,
        let headerData = Self.decode(String(parts[0])),
        let payload = Self.decode(String(parts[1])),
        let signature = Self.decode(String(parts[Self.segmentCount - 1]))
      else { return false }
      let decoder = JSONDecoder()
      let header = try decoder.decode(Header.self, from: headerData)
      guard header.alg == Self.algorithm, !header.kid.isEmpty,
        let key = try publicKey(id: header.kid)
      else { return false }
      let signed = Data(parts.dropLast().joined(separator: ".").utf8)
      guard
        SecKeyVerifySignature(
          key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil)
      else { return false }
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      let claims = try decoder.decode(Claims.self, from: payload)
      let time = now().timeIntervalSince1970
      return claims.iss == Self.issuer && claims.aud.values.contains(Self.audience)
        && claims.repository == repository && claims.runId == run
        && Double(claims.exp) > time - Self.allowance
        && Double(claims.nbf ?? 0) <= time + Self.allowance
        && Double(claims.iat ?? 0) <= time + Self.allowance
    }

    private static func decode(_ text: String) -> Data? {
      let base64 = text.replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
      let block = 4
      let padding = (block - base64.count % block) % block
      return Data(base64Encoded: base64 + String(repeating: "=", count: padding))
    }
  }

  // MARK: - GitHub public keys

  extension CIProof {
    private struct KeySet: Decodable {
      let keys: [Key]
    }

    private struct Key: Decodable {
      let kid: String
      let kty: String
      let use: String?
      let alg: String?
      let modulus: String?
      let exponent: String?

      enum CodingKeys: String, CodingKey {
        case kid
        case kty
        case use
        case alg
        case modulus = "n"
        case exponent = "e"
      }
    }

    private func publicKey(id: String) throws -> SecKey? {
      guard let url = URL(string: Self.issuer + "/.well-known/jwks"),
        let data = fetch(URLRequest(url: url, timeoutInterval: Self.timeout))
      else { return nil }
      let set = try JSONDecoder().decode(KeySet.self, from: data)
      guard let key = set.keys.first(where: { $0.kid == id }),
        key.kty == "RSA", (key.use ?? "sig") == "sig",
        (key.alg ?? Self.algorithm) == Self.algorithm,
        let modulus = key.modulus.flatMap(Self.decode), !modulus.isEmpty,
        let exponent = key.exponent.flatMap(Self.decode), !exponent.isEmpty
      else { return nil }
      let encoding = Self.sequence(Self.integer(modulus) + Self.integer(exponent))
      let attributes = [
        kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
      ]
      return SecKeyCreateWithData(encoding as CFData, attributes as CFDictionary, nil)
    }

    /// Security expects a PKCS #1 sequence of two positive DER integers.
    private static func integer(_ bytes: Data) -> Data {
      let signBit: UInt8 = 0x80
      var value = bytes
      if let first = bytes.first, first >= signBit {
        value.insert(0, at: value.startIndex)
      }
      let integerTag: UInt8 = 0x02
      return Data([integerTag]) + length(value.count) + value
    }

    private static func sequence(_ bytes: Data) -> Data {
      let sequenceTag: UInt8 = 0x30
      return Data([sequenceTag]) + length(bytes.count) + bytes
    }

    private static func length(_ count: Int) -> Data {
      let longForm: UInt8 = 0x80
      if count < Int(longForm) { return Data([UInt8(count)]) }
      let bytes = withUnsafeBytes(of: count.bigEndian) { Data($0.drop { $0 == 0 }) }
      return Data([longForm | UInt8(bytes.count)]) + bytes
    }
  }
#endif
