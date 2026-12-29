//
//  LintFileListTests.swift
//  SwiftMkCoreTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import SwiftMkCore

// MARK: - LintFileListTests

/// File selection reads its settings from the process environment.
extension EnvironmentSerialized {
  @Suite enum LintFileListTests {
    private static let settings = [
      "SWIFT_MK_GENERATE_OUTPUTS", "SWIFT_FORMAT_EXCLUDE_PATHS", "LINT_FILES",
      "LINTED_FILE", "LINT_FINDING", "LINT_LINE_RANGES", "SWIFTLINT", "SWIFTLINT_FLAGS",
      "SWIFT_FORMAT",
      "SWIFTCHECK_EXTRA_FLAGS", "SWIFT_MK_SWIFTLINT_CONFIG", "GITHUB_ACTIONS",
      "GITHUB_RUN_ID",
    ]

    @Test
    static func listsAppAndTestFilesFromGit() throws {
      let tracked = [
        "Tools/DevTests/A.swift", "Sources/App/B.swift", "Sources/Gen/C.swift",
        "Sources/App/Deleted.swift", "Vendor/E.swift",
      ]
      try withRepository(tracked: tracked) { root in
        try write("Sources/App/D.swift", in: root)
        try FileManager.default.removeItem(atPath: root + "/Sources/App/Deleted.swift")
        setenv("SWIFT_MK_GENERATE_OUTPUTS", "./Sources/Gen/", 1)
        setenv("SWIFT_FORMAT_EXCLUDE_PATHS", "^Vendor/", 1)

        let files = try #require(LintFileList.selected(context: .current()))
        #expect(files.app == ["Sources/App/B.swift", "Sources/App/D.swift", "Vendor/E.swift"])
        #expect(files.tests == ["Tools/DevTests/A.swift"])
        // An exclusion applies only to the check that reads its setting.
        #expect(
          files.all(excluding: "SWIFT_FORMAT_EXCLUDE_PATHS") == [
            "Sources/App/B.swift", "Sources/App/D.swift", "Tools/DevTests/A.swift",
          ])
      }
    }

    @Test
    static func rejectsRequestedPathsAndExclusionsThatWouldSkipFiles() throws {
      try withRepository(tracked: ["My App/A.swift", "Sources/B.swift"]) { _ in
        setenv("LINT_FILES", "My App/A.swift\n", 1)
        #expect(LintFileList.selected(context: .current())?.app == ["My App/A.swift"])
        setenv("LINT_FILES", "./Sources/B.swift", 1)
        #expect(LintFileList.selected(context: .current())?.app == ["Sources/B.swift"])
        setenv("LINT_FILES", "Sources/Missing.swift", 1)
        #expect(LintFileList.selected(context: .current()) == nil)

        unsetenv("LINT_FILES")
        for pattern in ["^Vendor/,[", "^Vendor/|"] {
          setenv("SWIFT_FORMAT_EXCLUDE_PATHS", pattern, 1)
          #expect(LintFileList.selected(context: .current()) == nil)
        }
      }
    }

    @Test
    static func testFileHeaderFollowsTheGitHubActionsConfiguration() throws {
      try withRepository(tracked: ["Tests/ExampleTests.swift"]) { _ in
        let files = try #require(LintFileList.selected(context: .current()))
        let hosted = try #require(
          SwiftlintCapture.invocations(onlyRules: [], flags: [], files: files).first)
        #expect(!hosted.arguments.contains("file_header"))
        #expect(hosted.arguments.contains("empty_xctest_method"))
        unsetenv("GITHUB_ACTIONS")
        let local = try #require(
          SwiftlintCapture.invocations(onlyRules: [], flags: [], files: files).first)
        #expect(local.arguments.contains("file_header"))
      }
    }

    @Test
    static func bothSwiftlintChecksReportAFailedAppRun() throws {
      try withRepository(tracked: ["Sources/A.swift", "Tests/ATests.swift"]) { root in
        try useSwiftlint(in: root)
        setenv("LINT_FINDING", finding(file: "Tests/ATests.swift", line: 1), 1)
        let scan = SwiftlintScan(context: .current())
        let failure = try #require(scan.style.first(where: SwiftlintCapture.isToolFailure))
        #expect(failure.message.contains("exit status 1"))
        #expect(failure.message.contains("App scan failed."))
        #expect(scan.complexity.contains(where: SwiftlintCapture.isToolFailure))
      }
    }

    @Test
    static func stagedLintChecksANestedPackageAndNamesWithSpaces() throws {
      try withRepository(tracked: ["Package/My App/A.swift"]) { root in
        #expect(FileManager.default.changeCurrentDirectoryPath(root + "/Package"))
        setenv("SWIFT_FORMAT", "/usr/bin/true", 1)

        try useSwiftlint(in: root)
        setenv("LINTED_FILE", root + "/linted", 1)
        let changedLine = 1
        let unchangedLine = 9
        for line in [changedLine, unchangedLine] {
          setenv("LINT_FINDING", finding(file: "My App/A.swift", line: line), 1)
          unsetenv("LINT_FILES")
          unsetenv("LINT_LINE_RANGES")
          #expect(Lint.runLintDiff(context: .current()) == (line == unchangedLine))
          let linted = try String(contentsOfFile: root + "/linted", encoding: .utf8)
          #expect(linted == "My App/A.swift")
        }
      }
    }

    @Test
    static func sourceChecksRunWithoutAProjectOrSigningTeam() throws {
      try withRepository(tracked: ["Sources/App.swift"]) { _ in
        let saved = Environment.snapshot([
          "SWIFT_MK_REQUIRED_SETTINGS", "DEVELOPMENT_TEAM", "SWIFT_GENERATE_CMD",
          "SWIFT_MK_GENERATED", "SWIFT_LOG_AUDIT_CMD",
        ])
        defer { saved.restore() }
        setenv("SWIFT_MK_REQUIRED_SETTINGS", "DEVELOPMENT_TEAM", 1)
        unsetenv("DEVELOPMENT_TEAM")
        unsetenv("SWIFT_MK_GENERATED")
        setenv("SWIFT_GENERATE_CMD", "/usr/bin/false", 1)
        setenv("SWIFT_LOG_AUDIT_CMD", "/usr/bin/false", 1)
        setenv("SWIFT_FORMAT", "/usr/bin/true", 1)
        setenv("SWIFTLINT", "/usr/bin/true", 1)
        #expect(Lint.runLint(context: .current()))
        #expect(!Lint.runTest(context: .current()))
        #expect(Env.get("SWIFT_MK_GENERATED").isEmpty)
      }
    }

    @Test
    static func fullLintRejectsFileFilters() throws {
      try withRepository(tracked: ["Sources/App.swift"]) { _ in
        for key in ["LINT_FILES", "LINT_LINE_RANGES"] {
          setenv(key, "Sources/App.swift", 1)
          #expect(!Lint.runLint(context: .current()))
          unsetenv(key)
        }
      }
    }

    @Test
    static func forceUnwrapOnlyFailsInAppSources() throws {
      let app = "Sources/App/Example.swift"
      let test = "Tools/DevTests/Example.swift"
      try withRepository(tracked: [app, test]) { root in
        for file in [app, test] {
          try "let value = Int(\"1\")!\n".write(
            toFile: root + "/" + file, atomically: true, encoding: .utf8)
        }
        setenv("SWIFTCHECK_EXTRA_FLAGS", "-force_unwrap", 1)
        let findings = try Swiftcheck.capture(context: .current())
        #expect(findings.map(\.file) == [app])
        #expect(findings.map(\.ruleId) == ["force_unwrap"])
      }
    }

    // MARK: helpers

    private static func finding(file: String, line: Int) -> String {
      """
      [{"character":1,"file":"\(file)","line":\(line),"reason":"test finding",\
      "rule_id":"file_header","severity":"Error","type":"File Header"}]
      """
    }

    private static func write(_ file: String, in root: String) throws {
      let path = URL(fileURLWithPath: root).appendingPathComponent(file)
      try FileManager.default.createDirectory(
        at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
      try "let value = 1\n".write(to: path, atomically: true, encoding: .utf8)
    }

    private static func useSwiftlint(in root: String) throws {
      let path = root + "/fake-swiftlint"
      let fixture =
        BootstrapHelperRunner.repositoryRoot()
        + "/Tests/SwiftMkCoreTests/Fixtures/lint-files.sh"
      try FileManager.default.copyItem(atPath: fixture, toPath: path)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
      setenv("SWIFTLINT", path, 1)
    }

    /// Stages `tracked` in a new repository and makes it the working directory.
    private static func withRepository(
      tracked: [String], _ body: (String) throws -> Void
    ) throws {
      try TestGlobalLock.withLock {
        let root = NSTemporaryDirectory() + "swiftmk-lint-files-" + UUID().uuidString
        defer { removeTemporary(root) }
        for file in tracked {
          try write(file, in: root)
        }
        let initialized = Shell.run("git", ["init", root])
        try #require(initialized.status == 0, "\(initialized)")
        let staged = Shell.run("git", ["-C", root, "add"] + tracked)
        try #require(staged.status == 0, "\(staged)")

        let saved = Environment.snapshot(settings)
        defer { saved.restore() }
        for setting in settings {
          unsetenv(setting)
        }
        // SwiftLint settings do not need a Git identity in GitHub Actions.
        setenv("GITHUB_ACTIONS", "true", 1)
        setenv("GITHUB_RUN_ID", "1", 1)
        let savedDirectory = FileManager.default.currentDirectoryPath
        defer { FileManager.default.changeCurrentDirectoryPath(savedDirectory) }
        #expect(FileManager.default.changeCurrentDirectoryPath(root))
        try body(root)
      }
    }
  }
}
