//
//  CIProofTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

#if canImport(Security)
  import Security

  // MARK: - CIProofTests

  enum CIProofTests {
    private static let environment = [
      "GITHUB_ACTIONS": "true", "GITHUB_RUN_ID": "123", "GITHUB_REPOSITORY": "sample/project",
      "ACTIONS_ID_TOKEN_REQUEST_URL": "https://runner.example/request?api-version=1",
      "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "fixture",
    ]
    private static let audience = "goodkind.io/swift-makefile/ci-build"
    private static let issuer = "https://token.actions.githubusercontent.com"

    @Test
    static func requiresAValidSignatureAndMatchingClaims() throws {
      let signer = try Signer()
      let valid = try signer.proof()
      #expect(valid.isValid(environment: environment))
      var other = environment
      other["GITHUB_REPOSITORY"] = "sample/other"
      #expect(!valid.isValid(environment: other))
      other = environment
      other["GITHUB_RUN_ID"] = "999"
      #expect(!valid.isValid(environment: other))
      #expect(try !signer.proof(expiration: 969).isValid(environment: environment))
      #expect(try signer.proof(expiration: 971).isValid(environment: environment))
      #expect(try !signer.proof(issued: 1031).isValid(environment: environment))
      #expect(try !signer.proof(issuer: "https://example.org").isValid(environment: environment))
      #expect(try !signer.proof(audience: "other").isValid(environment: environment))
      #expect(try !signer.proof(changedSignature: true).isValid(environment: environment))
      #expect(try !signer.proof(algorithm: "RS512").isValid(environment: environment))
    }

    @Test
    static func missingRequestURLRunsLintWithoutRequestingCredentials() {
      var missing = environment
      missing.removeValue(forKey: "ACTIONS_ID_TOKEN_REQUEST_URL")
      let proof = CIProof(
        fetch: { _ in
          Issue.record("The verifier requested a token without a request URL.")
          return nil
        }, now: { Date(timeIntervalSince1970: 1000) })
      #expect(!proof.isValid(environment: missing))
    }

    // MARK: - Signer

    private struct Signer {
      let key: SecKey
      let keys: Data

      init() throws {
        let attributes: [String: NSObject] = [
          kSecAttrKeyType as String: kSecAttrKeyTypeRSA as NSString,
          kSecAttrKeySizeInBits as String: NSNumber(value: 2048),
        ]
        let created = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        key = created
        let publicKey = try #require(SecKeyCopyPublicKey(created))
        let bytes = try #require(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
        // Security exports the 2048-bit modulus before the DER integer for 65537.
        let exponent = Data([2, 3, 1, 0, 1])
        try #require(bytes.suffix(exponent.count) == exponent)
        let modulus = bytes.dropLast(exponent.count).suffix(256)
        keys = Data(
          """
          {"keys":[{"kid":"fixture","kty":"RSA","n":"\(Self.encode(modulus))","e":"AQAB"}]}
          """.utf8)
      }

      func proof(
        expiration: Int = 1100,
        issued: Int = 990,
        issuer: String = CIProofTests.issuer,
        audience: String = CIProofTests.audience,
        algorithm: String = "RS256",
        changedSignature: Bool = false
      ) throws -> CIProof {
        let header = #"{"alg":"\#(algorithm)","kid":"fixture"}"#
        let claims = """
          {"iss":"\(issuer)","aud":["\(audience)"],"exp":\(expiration),"iat":\(issued),
          "nbf":990,"repository":"sample/project","run_id":"123"}
          """
        let signed = Self.encode(Data(header.utf8)) + "." + Self.encode(Data(claims.utf8))
        var signature =
          try #require(
            SecKeyCreateSignature(
              key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, nil)) as Data
        if changedSignature { signature[0] ^= 1 }
        let response = Data(#"{"value":"\#(signed).\#(Self.encode(signature))"}"#.utf8)
        let keySet = keys
        return CIProof(
          fetch: { request in
            #expect(request.timeoutInterval == 5)
            if request.url?.absoluteString == CIProofTests.issuer + "/.well-known/jwks" {
              #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
              return keySet
            }
            #expect(request.url?.query()?.contains(CIProofTests.audience) == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            return response
          }, now: { Date(timeIntervalSince1970: 1000) })
      }

      private static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "/", with: "_")
          .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
      }
    }
  }
#endif
