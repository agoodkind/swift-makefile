//
//  Scaffold.swift
//  SwiftMkCore
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation

// MARK: - Scaffold

public enum Scaffold {
  public enum Kind: String, Sendable {
    case swiftpm
    case tuist
    case xcode
    case xcodegen
  }

  private struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ message: String) {
      description = "scaffold: " + message
    }
  }

  public static func projectKind(in directory: URL) -> Kind? {
    func contains(_ name: String) -> Bool {
      FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }
    if contains("Project.swift") || contains("Workspace.swift") { return .tuist }
    if contains("project.yml") { return .xcodegen }
    do {
      if try !projects(in: directory).isEmpty { return .xcode }
    } catch {
      Output.error("scaffold: cannot list \(directory.path): \(error)")
      return nil
    }
    return contains("Package.swift") ? .swiftpm : nil
  }

  private static func projects(in directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { $0.hasSuffix(".xcodeproj") }
      .sorted()
  }

  public static func run(in directory: URL, dryRun: Bool = false) throws -> [String] {
    let project = directory.standardizedFileURL.resolvingSymlinksInPath()
    guard let kind = projectKind(in: project) else {
      throw Failure("Select a SwiftPM, Tuist, XcodeGen or Xcode project with --directory.")
    }
    let root = repository(containing: project)
    let relative = project.pathComponents.dropFirst(root.pathComponents.count).joined(
      separator: "/")
    var files = try localFiles(in: project, kind: kind)
    for name in ["ci.yml", "release.yml"] {
      let path = root.appendingPathComponent(".github/workflows/" + name)
      let template = try workflow(name, directory: relative)
      if let current = try read(path), !current.isEmpty {
        guard current.contains("swift-makefile/.github/workflows/_" + name + "@") else {
          Output.warning("scaffold: keeping the existing workflow at \(path.path).")
          continue
        }
        files[path] = try repairPermissions(in: current, template: template)
      } else {
        files[path] = template
      }
    }
    var changes: [String] = []
    for path in files.keys.sorted(by: { $0.path < $1.path }) {
      guard let contents = files[path], try read(path) != contents else { continue }
      changes.append(path.path)
      if !dryRun {
        try FileManager.default.createDirectory(
          at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: path, options: .atomic)
      }
    }
    return changes
  }

  private static func repository(containing directory: URL) -> URL {
    var parent = directory
    while parent.path != "/" {
      if FileManager.default.fileExists(atPath: parent.appendingPathComponent(".git").path) {
        return parent
      }
      parent.deleteLastPathComponent()
    }
    return directory
  }

  private static func read(_ file: URL) throws -> String? {
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try String(contentsOf: file, encoding: .utf8)
  }

  private static func resource(_ name: String) throws -> String {
    guard let data = LintResources.embedded(name), !data.isEmpty,
      let text = String(data: data, encoding: .utf8)
    else { throw Failure("Reinstall swift-mk. The engine lacks \(name).") }
    return text
  }
}

// MARK: - Workflow callers

extension Scaffold {
  private static func workflow(_ name: String, directory: String) throws -> String {
    var inputs = ""
    if !directory.isEmpty {
      guard directory.wholeMatch(of: #/[A-Za-z0-9_./-]+/#) != nil else {
        throw Failure("Use letters, digits, dots, hyphens or underscores in the nested path.")
      }
      if name == "ci.yml" { inputs = "    with:\n" }
      inputs += "      project-directory: \"\(directory)\"\n"
      inputs += "      make-args: \"-C \(directory)\"\n"
      inputs += "      dist-dir: \"\(directory)/dist\"\n"
    }
    return try resource("scaffold/" + name)
      .replacingOccurrences(of: "[[DIRECTORY]]", with: inputs)
  }

  private static func permissionValue(_ line: String, key: String) -> String {
    let trimmed = line.dropFirst(key.count).prefix { $0 != "#" }
    return trimmed.trimmingCharacters(in: .whitespaces)
  }

  private static func repairPermissions(in current: String, template: String) throws -> String {
    guard let first = template.range(of: "permissions:\n"),
      let last = template[first.upperBound...].range(of: "\n\n")
    else { throw Failure("The workflow template lacks permissions.") }
    let section = String(template[first.upperBound..<last.lowerBound])
    var lines = current.components(separatedBy: "\n")
    guard let index = lines.firstIndex(where: { $0.hasPrefix("permissions:") }) else {
      guard let jobs = lines.firstIndex(where: { $0.hasPrefix("jobs:") }) else {
        throw Failure("Add a jobs section to the workflow before running scaffold.")
      }
      lines.insert("permissions:\n" + section + "\n", at: jobs)
      return lines.joined(separator: "\n")
    }
    let mode = permissionValue(lines[index], key: "permissions:")
    if mode == "write-all" { return current }
    guard ["", "{}", "read-all"].contains(mode) else {
      throw Failure("Expand inline workflow permissions to a YAML block and retry.")
    }
    if !mode.isEmpty { lines[index] = "permissions:" }
    let end =
      lines.indices.dropFirst(index + 1).first { number in
        let line = lines[number]
        return !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("#")
      } ?? lines.count
    let entries = lines[(index + 1)..<end]
    let firstKey = entries.first { line in
      let value = line.trimmingCharacters(in: .whitespaces)
      return !value.isEmpty && !value.hasPrefix("#")
    }
    let indent =
      firstKey.map { line in
        String(line.prefix { $0 == " " })
      } ?? "  "
    var missing: [String] = []
    for templateLine in section.components(separatedBy: "\n") {
      let permission = indent + templateLine.trimmingCharacters(in: .whitespaces)
      let key = String(permission.prefix { $0 != ":" }) + ":"
      if let position = lines[(index + 1)..<end].firstIndex(where: { $0.hasPrefix(key) }) {
        let value = permissionValue(lines[position], key: key)
        if value != "write", !permission.hasSuffix(": " + value) {
          let comment = lines[position].firstIndex(of: "#").map { offset in
            " " + lines[position][offset...]
          }
          lines[position] = permission + (comment ?? "")
        }
      } else {
        missing.append(permission)
      }
    }
    lines.insert(contentsOf: missing, at: index + 1)
    return lines.joined(separator: "\n")
  }
}

// MARK: - Project files

extension Scaffold {
  private static func localFiles(in project: URL, kind: Kind) throws -> [URL: String] {
    let makefile = project.appendingPathComponent("Makefile")
    let bootstrap = project.appendingPathComponent("bootstrap.mk")
    let example = project.appendingPathComponent("Config/local.xcconfig.example")
    let agents = project.appendingPathComponent("AGENTS.md")
    let ignore = project.appendingPathComponent(".gitignore")
    var files = [bootstrap: try resource("bootstrap.mk")]
    let existing = try read(makefile) ?? ""
    let empty = existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    do {
      let settings = try projectSettings(kind, in: project)
      let template = try resource("scaffold/Makefile.tmpl")
        .replacingOccurrences(of: "[[PROJECT]]", with: settings)
      if empty {
        files[makefile] = template
      } else if existing != template {
        Output.warning("scaffold: keeping the customized Makefile at \(makefile.path).")
      }
    } catch {
      if empty { throw error }
      Output.warning("scaffold: keeping the customized Makefile at \(makefile.path): \(error)")
    }
    if try read(example) == nil {
      files[example] = try resource("scaffold/local.xcconfig.example")
    }
    files[agents] = try instructions(in: read(agents) ?? "")
    let current = try read(ignore) ?? ""
    let lines = Set(current.components(separatedBy: .newlines))
    var patterns = try resource("scaffold/gitignore.tmpl").split(separator: "\n").map(String.init)
    if kind == .tuist { patterns += ["/*.xcworkspace", "/*.xcodeproj", "/Derived/"] }
    if kind == .xcodegen { patterns.append("/*.xcodeproj") }
    let missing = patterns.filter { !lines.contains($0) }
    if !missing.isEmpty {
      let separator = current.isEmpty || current.hasSuffix("\n") ? "" : "\n"
      files[ignore] = current + separator + missing.joined(separator: "\n") + "\n"
    }
    return files
  }

  private static func instructions(in current: String) throws -> String {
    let section = try resource("scaffold/agents.md").trimmingCharacters(in: .newlines)
    let begin = current.range(of: "<!-- swift-mk:begin -->")
    let end = current.range(of: "<!-- swift-mk:end -->")
    if let begin, let end, begin.upperBound <= end.lowerBound {
      return current.replacingCharacters(in: begin.lowerBound..<end.upperBound, with: section)
    }
    guard begin == nil, end == nil else {
      throw Failure("Repair the swift-mk section markers in AGENTS.md and retry.")
    }
    let separator = current.isEmpty ? "" : (current.hasSuffix("\n") ? "\n" : "\n\n")
    return current + separator + section + "\n"
  }

  private static func projectSettings(_ kind: Kind, in directory: URL) throws -> String {
    guard kind != .swiftpm else { return "" }
    let project = try projectName(kind, in: directory)
    guard !project.isEmpty,
      project.rangeOfCharacter(from: CharacterSet(charactersIn: "$#\n")) == nil
    else { throw Failure("Choose a project name that Make can use.") }
    let container =
      kind == .tuist
      ? "WORKSPACE := \(project).xcworkspace" : "PROJECT := \(project).xcodeproj"
    return """
      SWIFT_XCODE_GENERATOR := \(kind.rawValue)
      SWIFT_XCODE_SCHEME := \(project)
      SWIFT_XCODE_\(container)

      """
  }

  private static func projectName(_ kind: Kind, in directory: URL) throws -> String {
    switch kind {
    case .swiftpm:
      return ""
    case .xcode:
      let candidates = try projects(in: directory)
      guard candidates.count == 1, let file = candidates.first else {
        throw Failure("Set the project and scheme in a Makefile before scaffolding this directory.")
      }
      return (file as NSString).deletingPathExtension
    case .xcodegen:
      let file = directory.appendingPathComponent("project.yml")
      let spec = try String(contentsOf: file, encoding: .utf8)
      for line in spec.split(separator: "\n") where line.hasPrefix("name:") {
        let name = line.dropFirst("name:".count).prefix { $0 != "#" }
        return name.trimmingCharacters(in: CharacterSet(charactersIn: "'\" \t"))
      }
      throw Failure("Set the name in project.yml.")
    case .tuist:
      for file in ["Workspace.swift", "Project.swift"] {
        if let contents = try read(directory.appendingPathComponent(file)),
          let match = contents.firstMatch(of: /(?:Workspace|Project)\s*\(\s*name:\s*"([^"]+)"/)
        {
          return String(match.1)
        }
      }
      throw Failure("Set the Tuist workspace and scheme in a Makefile before scaffolding.")
    }
  }
}
