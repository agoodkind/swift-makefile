//
//  FileAnalysisCache.swift
//  SwiftCheckCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-26.
//  Copyright © 2026, all rights reserved.
//

#if os(macOS)
  import CryptoKit
  import Foundation
  import OSLog

  // MARK: - FileAnalysisCache

  /// Each entry stores the raw findings before swift-mk applies exclusions and baselines.
  final class FileAnalysisCache {
    private struct Entry: Codable {
      let digest: Data
      let findings: [Violation]
    }

    private static let logger = Logger(subsystem: "swiftcheck-extra", category: "cache")
    private let url: URL
    private let configuration: SHA256
    private var entries: [String: Entry] = [:]
    private var changed = false

    convenience init?(url: URL, rules: Set<Rule>) {
      guard let executable = Bundle.main.executableURL else { return nil }
      do {
        // SwiftPM links SwiftSyntax and the rule implementations into the analyzer.
        let binary = try Data(contentsOf: executable, options: .mappedIfSafe)
        self.init(url: url, rules: rules, binary: binary)
      } catch {
        Self.logger.warning("Cannot read analyzer for cache lookup. Scanning all files. \(error)")
        return nil
      }
    }

    init(url: URL, rules: Set<Rule>, binary: Data) {
      self.url = url
      var hash = SHA256()
      hash.update(data: Data(SHA256.hash(data: binary)))
      hash.update(data: Data(rules.map(\.rawValue).sorted().joined(separator: ",").utf8))
      hash.update(data: Data([0]))
      configuration = hash
      if FileManager.default.fileExists(atPath: url.path) {
        do {
          entries = try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: url))
        } catch {
          Self.logger.warning("Cannot read cached findings. Scanning all files. \(error)")
        }
      }
    }

    func findings(path: String, source: String, analyze: () -> [Violation]) -> [Violation] {
      var hash = configuration
      hash.update(data: Data(path.utf8))
      hash.update(data: Data([0]))
      hash.update(data: Data(source.utf8))
      let digest = Data(hash.finalize())
      if let entry = entries[path], entry.digest == digest {
        return entry.findings
      }
      let findings = analyze()
      entries[path] = Entry(digest: digest, findings: findings)
      changed = true
      return findings
    }

    func save() {
      guard changed else { return }
      do {
        Self.logger.debug("Saving analyzer findings")
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
      } catch {
        Self.logger.warning("Cannot save findings for future scans. \(error)")
      }
    }
  }
#endif
