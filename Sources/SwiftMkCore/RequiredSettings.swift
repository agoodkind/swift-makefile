//
//  RequiredSettings.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - RequiredSettings

public enum RequiredSettings {
  public static func missing(
    names: [String], environment: [String: String], localXcconfig: [String: String]
  ) -> [String] {
    names.filter { name in
      let values = [environment[name], localXcconfig[name]]
      return values.allSatisfy { value in
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
    }
  }

  public static func message(missing: [String], command: String) -> String {
    let list = missing.joined(separator: ", ")
    let subject = missing.count == 1 ? "it is" : "they are"
    let pronoun = missing.count == 1 ? "it" : "them"
    return """
      swift-mk: this build needs \(list), and \(subject) not set.
        Set \(pronoun) in ~/.zshenv.local, then open a new shell.
        Then run: make \(command)
        Do not edit the Makefile or skip lint to continue.
      """
  }

  public static func check(command: String) -> Bool {
    let names = Env.words(Env.get("SWIFT_MK_REQUIRED_SETTINGS"))
    guard !names.isEmpty else { return true }
    let path = SigningBuildConfig.defaultLocalXcconfigPath
    let local = SigningBuildConfig.xcconfigValues(atPath: path)
    let absent = missing(
      names: names, environment: ProcessInfo.processInfo.environment, localXcconfig: local)
    guard absent.isEmpty else {
      Output.emitStandardError(message(missing: absent, command: command) + "\n")
      return false
    }
    return true
  }
}
