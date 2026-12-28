//
//  MakeMaintenance.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - MakeMaintenance

enum MakeMaintenance {
  private static var manager: FileManager { .default }
  private static let hookName = "pre-commit"
  private static let executableMode = 0o755

  static func run(_ target: String) -> Int32? {
    let root = URL(fileURLWithPath: manager.currentDirectoryPath, isDirectory: true)
    do {
      switch target {
      case "clean":
        return BuildLock.withLock {
          clean(
            in: root,
            derivedData: Env.get("SWIFT_MK_DERIVED_DATA", ".derived-data"),
            command: Env.get("SWIFT_CLEAN_CMD"),
            cleanPackage: { SwiftPM.clean() },
            runCommand: { Shell.runForwardingOutput("/bin/sh", ["-c", $0]) })
        }
      case "install-hooks":
        return try installHooks(in: root, destination: hookDirectory())
      case "xcode-file-header":
        return try updateHeader(in: root)
      case "smoke-fetch":
        return try smokeFetch(in: root, environment: ProcessInfo.processInfo.environment)
      case "update-swift-mk", "swift-mk-sync":
        return try refresh(target: target, in: root)
      default:
        return nil
      }
    } catch {
      Output.error("\(target): \(error)")
      return 1
    }
  }

  // MARK: Cleaning

  static func clean(
    in root: URL,
    derivedData: String,
    command: String,
    cleanPackage: () -> Int32,
    runCommand: (String) -> Int32
  ) -> Int32 {
    let paths = [".build", ".make/.build", derivedData]
    let directories = paths.map { path in
      URL(fileURLWithPath: path, isDirectory: true, relativeTo: root).standardizedFileURL
    }
    guard directories.allSatisfy({ canRemove($0, in: root) }) else { return 1 }
    if manager.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
      let status = cleanPackage()
      guard status == 0 else {
        Output.error("clean: swift package clean exited \(status)")
        return status
      }
    }
    do {
      for directory in directories where manager.fileExists(atPath: directory.path) {
        try manager.removeItem(at: directory)
      }
    } catch {
      Output.error("clean: \(error)")
      return 1
    }
    guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
    let status = runCommand(command)
    if status != 0 {
      Output.error("clean: SWIFT_CLEAN_CMD exited \(status)")
    }
    return status
  }

  private static func canRemove(_ directory: URL, in root: URL) -> Bool {
    let resolved = directory.resolvingSymlinksInPath()
    guard
      Toolchain.isWipeableDerivedData(
        resolved.path, relativeTo: root.resolvingSymlinksInPath().path)
    else {
      Output.error("clean: refusing to remove \(directory.path) outside the checkout.")
      return false
    }
    var isDirectory: ObjCBool = false
    if manager.fileExists(atPath: directory.path, isDirectory: &isDirectory), !isDirectory.boolValue
    {
      Output.error("clean: \(directory.path) is not a directory.")
      return false
    }
    return true
  }

  // MARK: Xcode

  private static func updateHeader(in root: URL) throws -> Int32 {
    guard case .success(let identity) = GitIdentity.load(directory: root.path) else {
      return Build.isGitHubActionsCI(
        githubActions: Env.get("GITHUB_ACTIONS"), githubRunId: Env.get("GITHUB_RUN_ID")) ? 0 : 1
    }
    let home = manager.homeDirectoryForCurrentUser
    let defaultPath = home.appendingPathComponent("Library/Developer/Xcode/UserData").path
    let destination = URL(fileURLWithPath: Env.get("XCODE_TEMPLATE_DIR", defaultPath))
    try writeHeader(identity: identity, in: destination)
    return 0
  }

  static func writeHeader(identity: GitIdentity, in directory: URL) throws {
    let header = """
      //
      //  ___FILENAME___
      //  ___PACKAGENAME___
      //
      //  Created by \(identity.name) <\(identity.email)> on ___DATE___.
      //  Copyright © ___YEAR___, all rights reserved.
      //
      """
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .xml
    let data = try encoder.encode(["FILEHEADER": header])
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    try Text.writeIfChanged(data, to: directory.appendingPathComponent("IDETemplateMacros.plist"))
  }

  // MARK: Git hooks

  private static func hookDirectory() -> URL {
    let data = Env.get("XDG_DATA_HOME", manager.homeDirectoryForCurrentUser.path + "/.local/share")
    let path = Env.get("SWIFT_MK_HOOKS_DIR", data + "/swift-makefile/hooks")
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  static func installHooks(
    in root: URL, destination: URL, environment: [String: String] = [:]
  ) throws -> Int32 {
    Output.debug("install-hooks: locating the repository hook directory")
    let arguments = [
      "-C", root.path, "rev-parse", "--path-format=absolute", "--git-common-dir", "--git-path",
      "hooks",
    ]
    let result = Shell.run("git", arguments, environment: environment)
    guard result.status == 0 else {
      Output.error("install-hooks: git rev-parse exited \(result.status): \(result.combined)")
      return result.status
    }
    let paths = result.stdout.split(separator: "\n").map { path in
      URL(fileURLWithPath: String(path)).resolvingSymlinksInPath()
    }
    guard let common = paths.first, let hooks = paths.last,
      hooks.path.hasPrefix(common.path + "/")
    else {
      Output.error("install-hooks: check core.hooksPath. Git reported \(result.stdout)")
      return 1
    }
    guard let data = LintResources.embedded("pre-commit.sh"), !data.isEmpty else {
      Output.error("install-hooks: swift-mk lacks the pre-commit hook. Reinstall swift-mk.")
      return 1
    }
    let canonical = destination.appendingPathComponent(hookName)
    let link = hooks.appendingPathComponent(hookName)
    guard destination.resolvingSymlinksInPath().path != hooks.path else {
      Output.error("install-hooks: SWIFT_MK_HOOKS_DIR must differ from \(hooks.path)")
      return 1
    }
    try manager.createDirectory(at: destination, withIntermediateDirectories: true)
    try Text.writeIfChanged(data, to: canonical)
    try manager.setAttributes([.posixPermissions: executableMode], ofItemAtPath: canonical.path)
    try manager.createDirectory(at: hooks, withIntermediateDirectories: true)
    try linkHook(canonical, at: link)
    return 0
  }

  private static func linkHook(_ hook: URL, at link: URL) throws {
    if try manager.contentsOfDirectory(atPath: link.deletingLastPathComponent().path)
      .contains(hookName)
    {
      let values = try link.resourceValues(forKeys: [.isSymbolicLinkKey])
      if values.isSymbolicLink == true {
        if try manager.destinationOfSymbolicLink(atPath: link.path) == hook.path { return }
        try manager.removeItem(at: link)
      } else {
        let backup = link.appendingPathExtension("backup." + UUID().uuidString)
        try manager.moveItem(at: link, to: backup)
        Output.info("install-hooks: saved the previous hook at \(backup.path)")
      }
    }
    try manager.createSymbolicLink(at: link, withDestinationURL: hook)
    Output.info("install-hooks: linked \(link.path) to \(hook.path)")
  }

  // MARK: Engine updates

  static func smokeFetch(
    in root: URL, environment: [String: String]
  ) throws -> Int32 {
    guard environment["_SWIFT_MK_PROVISIONED"] != "1" else {
      Output.error("smoke-fetch: disable offline mode to test a fresh download.")
      return 1
    }
    let directory = manager.temporaryDirectory.appendingPathComponent(
      "swift-mk-fetch-" + UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
      do {
        try manager.removeItem(at: directory)
      } catch {
        Output.warning("smoke-fetch: could not remove \(directory.path): \(error)")
      }
    }
    var isolated = environment
    for name in [
      "SWIFT_MK_BIN", "SWIFT_MK_DEV_DIR", "SWIFT_MK_BIN_VERIFIED",
      "SWIFT_MK_SWIFTLINT_CONFIG", "_SWIFT_MK_PROVISIONED",
    ] {
      isolated.removeValue(forKey: name)
    }
    isolated["SWIFT_MK_ROOT"] = directory.path
    isolated["PWD"] = directory.path
    isolated["SWIFT_MK_FORCE_REFRESH"] = "1"
    let script = root.appendingPathComponent(".make/swift-mk-bootstrap.sh")
    let binary = directory.appendingPathComponent(".make/swift-mk")
    let commands = [("/bin/bash", [script.path]), (binary.path, ["provision-bundle"])]
    for (program, arguments) in commands {
      let process = Process()
      process.currentDirectoryURL = directory
      process.executableURL = URL(fileURLWithPath: program)
      process.environment = isolated
      process.arguments = arguments
      try process.run()
      process.waitUntilExit()
      if process.terminationStatus != 0 {
        Output.error("smoke-fetch: \(program) exited \(process.terminationStatus)")
        return process.terminationStatus
      }
    }
    return try verifyBundle(in: directory, target: "smoke-fetch")
  }

  private static func refresh(target: String, in root: URL) throws -> Int32 {
    let script = root.appendingPathComponent(".make/swift-mk-bootstrap.sh")
    guard let size = try script.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
      Output.error("\(target): restore the empty bootstrap script at \(script.path)")
      return 1
    }
    let offline = Env.get("_SWIFT_MK_PROVISIONED") == "1"
    let status = Shell.runForwardingOutput(
      "/bin/bash", [script.path], environment: ["SWIFT_MK_FORCE_REFRESH": offline ? "0" : "1"])
    guard status == 0 else {
      Output.error("\(target): \(script.path) exited \(status)")
      return status
    }
    let binary = Env.get("SWIFT_MK_BIN", ".make/swift-mk")
    let provision = Shell.runForwardingOutput(binary, ["provision-bundle"])
    guard provision == 0 else {
      Output.error("\(target): provision-bundle exited \(provision)")
      return provision
    }
    return try verifyBundle(in: root, target: target)
  }

  private static func verifyBundle(in root: URL, target: String) throws -> Int32 {
    let shared = root.appendingPathComponent(".make/swift.mk")
    guard let bytes = try shared.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
      Output.error("\(target): provision-bundle wrote an empty \(shared.path)")
      return 1
    }
    Output.log("\(target): OK")
    return 0
  }
}
