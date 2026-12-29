//
//  DownstackWait.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-26.
//  Copyright © 2026, all rights reserved.
//

import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// MARK: - DownstackWait

/// Waits until the calling workflow finishes on the base branch of a stacked pull request.
public enum DownstackWait {
  struct RequestFailure: Error, CustomStringConvertible {
    let description: String
  }

  enum State: Equatable {
    case active(status: String)
    case branchDeleted
    case noRun
    case succeeded
    case unreadable
    case unsuccessful(conclusion: String, url: String)
  }

  private enum Decision {
    case fail
    case keepWaiting
    case proceed
  }

  struct Target {
    let repository: String
    let workflowPath: String
    let branch: String
  }

  private struct Reference: Decodable {
    struct Object: Decodable {
      let sha: String
    }

    let ref: String
    let object: Object
  }

  private struct RunList: Decodable {
    let workflowRuns: [Run]
  }

  private struct Run: Decodable {
    let id: Int
    let path: String
    let status: String
    let conclusion: String?
    let htmlUrl: String
  }

  /// Each check makes two requests. GitHub limits a repository's workflow tokens to
  /// 1,000 requests per hour.
  private static let pollInterval: TimeInterval = 120
  private static let requestTimeout: TimeInterval = 30
  /// A restarted or replaced run looks unsuccessful for a short time. Two checks in a
  /// row must agree before the wait ends without a successful run.
  private static let requiredConfirmations = 2
  private static let successStatus = 200
  private static let acceptedConclusions: Set<String> = ["success", "skipped", "neutral"]
}

// MARK: - DownstackWait

extension DownstackWait {
  /// Read the pull request from the CI environment and wait when the option is on.
  public static func run() -> Int32 {
    let branch = Env.get("SWIFT_MK_PR_BASE_BRANCH")
    guard Env.get("SWIFT_MK_WAIT_FOR_DOWNSTACK") == "true", !branch.isEmpty,
      branch != Env.get("SWIFT_MK_DEFAULT_BRANCH")
    else {
      Output.report("wait-for-downstack: this run does not wait")
      return 0
    }
    let repository = Env.get("GITHUB_REPOSITORY")
    let target = Target(
      repository: repository,
      workflowPath: workflowPath(
        reference: Env.get("GITHUB_WORKFLOW_REF"),
        repository: repository),
      branch: branch)
    let token = Env.get("GH_TOKEN")
    let succeeded = wait(
      for: target,
      fetch: { path in try get(path, token: token) },
      pause: { _ = DispatchSemaphore(value: 0).wait(timeout: .now() + pollInterval) })
    return succeeded ? 0 : 1
  }

  /// `owner/repo/.github/workflows/ci.yml@refs/pull/2/merge` becomes `.github/workflows/ci.yml`.
  static func workflowPath(reference: String, repository: String) -> String {
    let path = reference.split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
    let prefix = repository + "/"
    return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
  }

  static func wait(
    for target: Target,
    fetch: (String) throws -> Data,
    pause: () -> Void
  ) -> Bool {
    var previous: State?
    var repeats = 0
    while true {
      let state = readState(of: target, fetch: fetch)
      repeats = state == previous ? repeats + 1 : 1
      previous = state
      Output.report("wait-for-downstack: \(target.branch): \(state)")
      switch decision(state: state, confirmed: repeats >= requiredConfirmations) {
      case .proceed:
        return true
      case .fail:
        return false
      case .keepWaiting:
        pause()
      }
    }
  }

  private static func decision(state: State, confirmed: Bool) -> Decision {
    switch state {
    case .succeeded, .branchDeleted:
      return .proceed
    case .active:
      return .keepWaiting
    case .noRun:
      return confirmed ? .proceed : .keepWaiting
    case .unreadable:
      return confirmed ? .fail : .keepWaiting
    case let .unsuccessful(conclusion, url):
      guard confirmed else { return .keepWaiting }
      Output.error("CI on the pull request below ended with \"\(conclusion)\": \(url)")
      return .fail
    }
  }

  private static func readState(of target: Target, fetch: (String) throws -> Data) -> State {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    do {
      // This endpoint returns an empty list for a deleted branch instead of an error.
      let references = try decoder.decode(
        [Reference].self,
        from: fetch("repos/\(target.repository)/git/matching-refs/heads/\(target.branch)"))
      guard let head = references.first(where: { $0.ref == "refs/heads/\(target.branch)" })
      else { return .branchDeleted }
      let query = "head_sha=\(head.object.sha)&event=pull_request&per_page=100"
      let list = try decoder.decode(
        RunList.self,
        from: fetch("repos/\(target.repository)/actions/runs?\(query)"))
      let runs = list.workflowRuns.filter { $0.path == target.workflowPath }
      guard let newest = runs.max(by: { $0.id < $1.id }) else { return .noRun }
      return state(of: newest)
    } catch {
      Output.error("wait-for-downstack: could not read CI for \(target.branch): \(error)")
      return .unreadable
    }
  }

  private static func state(of run: Run) -> State {
    guard run.status == "completed" else { return .active(status: run.status) }
    let conclusion = run.conclusion ?? "none"
    guard acceptedConclusions.contains(conclusion) else {
      return .unsuccessful(conclusion: conclusion, url: run.htmlUrl)
    }
    return .succeeded
  }

  private static func get(_ path: String, token: String) throws -> Data {
    Output.debug("wait-for-downstack: GET \(path)")
    guard let url = URL(string: "https://api.github.com/\(path)") else {
      throw RequestFailure(description: "invalid path \(path)")
    }
    var request = URLRequest(url: url, timeoutInterval: requestTimeout)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let box = ResponseBox()
    let finished = DispatchSemaphore(value: 0)
    let task = URLSession.shared.dataTask(with: request) { data, response, error in
      let status = (response as? HTTPURLResponse)?.statusCode
      if let data, status == successStatus {
        box.store(.success(data))
      } else {
        let reason = error.map { "\($0)" } ?? "HTTP \(status ?? 0)"
        box.store(.failure(RequestFailure(description: reason)))
      }
      finished.signal()
    }
    task.resume()
    finished.wait()
    return try box.result.get()
  }
}

// MARK: - ResponseBox

/// Thread-safe holder for one synchronous URLSession result.
private final class ResponseBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Result<Data, DownstackWait.RequestFailure> = .failure(
    DownstackWait.RequestFailure(description: "no response"))

  func store(_ result: Result<Data, DownstackWait.RequestFailure>) {
    lock.lock()
    stored = result
    lock.unlock()
  }

  var result: Result<Data, DownstackWait.RequestFailure> {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}
