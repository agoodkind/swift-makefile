//
//  CIBrew.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-28.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - CIBrew

package struct CIBrew {
  struct Files {
    var refreshed: (String) -> Bool = { path in
      var directory: ObjCBool = false
      return FileManager.default.fileExists(atPath: path, isDirectory: &directory)
        && !directory.boolValue
    }
    var acquire: (String) throws -> Bool = { path in
      if mkdir(path, S_IRWXU) == 0 { return true }
      let code = errno
      if code == EEXIST {
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &directory),
          directory.boolValue
        {
          return false
        }
      }
      throw CIWorkflowSupport.Failure("Cannot create \(path): \(String(cString: strerror(code)))")
    }
    var release: (String) throws -> Void = { path in
      guard rmdir(path) == 0 else {
        throw CIWorkflowSupport.Failure(
          "Cannot remove \(path): \(String(cString: strerror(errno)))")
      }
    }
  }

  private static let lockTimeout: TimeInterval = 300
  private static let retryCount = 6
  private static let retryBase: TimeInterval = 10
  private static let retryCap: TimeInterval = 30
  private static let retryLimit: TimeInterval = 180
  private var workflow: CIWorkflowSupport
  private let files: Files

  package init() { self.init(workflow: CIWorkflowSupport(), files: Files()) }

  init(workflow: CIWorkflowSupport, files: Files) {
    self.workflow = workflow
    self.workflow.environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
    self.files = files
  }

  package func run(update: Bool, packages: [String]) throws {
    guard update || !packages.isEmpty else {
      throw CIWorkflowSupport.Failure("Supply packages or use --update.")
    }
    let marker =
      workflow.value("SWIFT_MK_BREW_BOOT_REFRESH_MARKER")
      ?? "/tmp/swift-mk-brew-boot-refreshed"
    if update {
      if files.refreshed(marker) {
        workflow.log("The pool refreshed Homebrew at boot. Skipping the update.")
      } else {
        try locked(["update"])
      }
    }
    if !packages.isEmpty { try locked(["install"] + packages) }
  }

  private func locked(_ arguments: [String]) throws {
    let path = workflow.value("SWIFT_MK_BREW_LOCK_DIR") ?? "/tmp/swift-mk-brew.lock.d"
    let deadline = workflow.now().addingTimeInterval(Self.lockTimeout)
    while try !files.acquire(path) {
      guard workflow.now() < deadline else {
        workflow.log("Homebrew lock timed out. Continuing without the lock.")
        try brew(arguments)
        return
      }
      workflow.sleep(1)
    }
    let result = Result { try brew(arguments) }
    try files.release(path)
    try result.get()
  }

  private func brew(_ arguments: [String]) throws {
    let raw = workflow.value("SWIFT_MK_BREW_RETRY_MAX_ATTEMPTS") ?? String(Self.retryCount)
    guard let attempts = Int(raw), attempts > 0 else {
      throw CIWorkflowSupport.Failure("Set SWIFT_MK_BREW_RETRY_MAX_ATTEMPTS to a positive integer.")
    }
    let base = try workflow.seconds("SWIFT_MK_BREW_RETRY_BASE_SECONDS", default: Self.retryBase)
    let cap = try workflow.seconds("SWIFT_MK_BREW_RETRY_CAP_SECONDS", default: Self.retryCap)
    let wait = try workflow.seconds(
      "SWIFT_MK_BREW_RETRY_MAX_WAIT_SECONDS", default: Self.retryLimit)
    let deadline = workflow.now().addingTimeInterval(wait)
    for attempt in 1...attempts {
      Output.debug("ci: running Homebrew attempt \(attempt) of \(attempts)")
      do {
        try workflow.run("brew", arguments, stream: true)
        return
      } catch let error as CIWorkflowSupport.Failure {
        let delay = min(cap, TimeInterval(attempt) * base)
        guard attempt < attempts, Self.contention(error.description),
          workflow.now().addingTimeInterval(delay) <= deadline
        else { throw error }
        workflow.log("Homebrew reported a busy lock. Retrying in \(delay) seconds.")
        workflow.sleep(delay)
      }
    }
  }

  private static func contention(_ message: String) -> Bool {
    let pattern =
      /already\s+locked|another\s+active\s+homebrew|another\s+.*process\s+is\s+already\s+running/
    return message.lowercased().contains(pattern)
  }
}
