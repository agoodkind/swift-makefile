//
//  BuildCache.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-06-10.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - BuildCache

struct BuildCache {
  let path: String

  private var name: String { (path as NSString).lastPathComponent }

  var statisticsArguments: [String] {
    name == "ccache" ? ["-s"] : ["--show-stats"]
  }

  // ccache needs the compiler's dependency file to cache Clang modules.
  var environment: [String: String] {
    guard name == "ccache" else { return [:] }
    return [
      "CCACHE_BASEDIR": Env.get("CCACHE_BASEDIR", FileManager.default.currentDirectoryPath),
      "CCACHE_DEPEND": Env.get("CCACHE_DEPEND", "1"),
      "CCACHE_NOHASHDIR": Env.get("CCACHE_NOHASHDIR", "1"),
      "CCACHE_SLOPPINESS": Env.get("CCACHE_SLOPPINESS", "modules"),
    ]
  }

  static func resolve(
    selection: String = Env.get("SWIFT_MK_BUILD_CACHE"),
    lookup: (String) -> String? = installedToolPath
  ) -> BuildCache? {
    let tools = ["ccache", "sccache"]
    let selected = selection.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if ["none", "off", "0"].contains(selected) { return nil }
    if selected.isEmpty {
      for tool in tools {
        if let executable = lookup(tool) { return BuildCache(path: executable) }
      }
      return nil
    }
    guard tools.contains(selected) else {
      Output.error("SWIFT_MK_BUILD_CACHE must be ccache, sccache, none, off, or 0.")
      return nil
    }
    guard let executable = lookup(selected) else {
      Output.warning("Cannot find \(selected) on PATH. Building without a compiler wrapper.")
      return nil
    }
    return BuildCache(path: executable)
  }

  private static func installedToolPath(_ tool: String) -> String? {
    for directory in Env.get("PATH").split(separator: ":") {
      let executable = (String(directory) as NSString).appendingPathComponent(tool)
      if FileManager.default.isExecutableFile(atPath: executable) { return executable }
    }
    return nil
  }

  // SwiftPM looks up a single executable for CC. Both tools support invocation as clang.
  func swiftPMEnvironment(
    in directory: URL = URL(fileURLWithPath: ".make")
  ) throws -> [String: String] {
    Output.debug("Preparing SwiftPM compiler links for \(name).")
    let manager = FileManager.default
    let folder = directory.appendingPathComponent(name)
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    var variables = environment
    for (variable, compiler) in [("CC", "clang"), ("CXX", "clang++")] {
      let link = folder.appendingPathComponent(compiler)
      variables[variable] = link.path
      do {
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: path)
      } catch CocoaError.fileWriteFileExists {
        let destination = try manager.destinationOfSymbolicLink(atPath: link.path)
        if destination == path { continue }
        try manager.removeItem(at: link)
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: path)
      }
    }
    return variables
  }

  func printStatistics() {
    let command = ([path] + statisticsArguments).joined(separator: " ")
    Output.logError("Compiler cache totals from \(command)")
    let status = Shell.runForwardingOutput(path, statisticsArguments)
    if status != 0 { Output.warning("\(command) exited \(status).") }
  }
}
