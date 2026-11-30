import Foundation
import Testing

private final class BundleMarker {}

/// Directory that holds the built `mdlint-ja` executable.
private var productsDirectory: URL {
  #if os(macOS)
    return Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
  #else
    return Bundle.main.bundleURL
  #endif
}

private struct CommandResult {
  var status: Int32
  var stdout: String
  var stderr: String
}

/// Runs the built command.
///
/// - Parameter input: The bytes to pass on standard input. The tests keep
///   them far below the size of a pipe buffer, so they are written in one go.
private func runMDLint(_ arguments: [String], in directory: URL, input: Data? = nil) throws
  -> CommandResult
{
  let process = Process()
  process.executableURL = productsDirectory.appendingPathComponent("mdlint-ja")
  process.arguments = arguments
  process.currentDirectoryURL = directory
  let out = Pipe()
  let err = Pipe()
  process.standardOutput = out
  process.standardError = err
  let stdin = input.map { _ in Pipe() }
  if let stdin { process.standardInput = stdin }
  try process.run()
  if let stdin, let input {
    stdin.fileHandleForWriting.write(input)
    try stdin.fileHandleForWriting.close()
  }
  let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  process.waitUntilExit()
  return CommandResult(status: process.terminationStatus, stdout: stdout, stderr: stderr)
}

private func makeTree(_ files: [String: String]) throws -> URL {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("mdlint-ja-tests-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  for (path, content) in files {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try content.write(to: url, atomically: true, encoding: .utf8)
  }
  return root
}

@Suite("mdlint-ja command")
struct MDLintCommandTests {
  @Test("lints a file once when several arguments reach it")
  func lintsFileOnceWhenReachableThroughSeveralArguments() throws {
    let root = try makeTree(["sub/s.md": "これはテストです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let once = try runMDLint(["sub/s.md"], in: root)
    let repeated = try runMDLint([".", "sub/s.md", "sub", "./sub/../sub/s.md"], in: root)

    let onceLines = once.stdout.split(separator: "\n")
    let repeatedLines = repeated.stdout.split(separator: "\n")
    #expect(!onceLines.isEmpty)
    #expect(!once.stdout.contains("No rule violations"))
    #expect(repeatedLines.count == onceLines.count)
  }

  @Test("fails for a path that does not exist but still lints the rest")
  func failsForMissingPath() throws {
    let root = try makeTree(["a.md": "これはテストです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let baseline = try runMDLint(["a.md"], in: root)
    let result = try runMDLint(["typo.md", "a.md"], in: root)

    #expect(baseline.stderr.isEmpty)
    #expect(baseline.status == 0)
    #expect(result.stderr == "error: typo.md: no such file or directory\n")
    #expect(result.stdout == baseline.stdout)
    #expect(result.status == 1)
  }

  @Test("reports every missing path and does not claim a clean run")
  func reportsEveryMissingPath() throws {
    let root = try makeTree(["clean.md": "これはテストです。\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let clean = try runMDLint(["clean.md"], in: root)
    let result = try runMDLint(["typo.md", "clean.md", "no-such-directory"], in: root)

    #expect(clean.status == 0)
    #expect(clean.stdout.contains("No rule violations"))
    #expect(
      result.stderr
        == "error: typo.md: no such file or directory\n"
        + "error: no-such-directory: no such file or directory\n")
    #expect(result.stdout.isEmpty)
    #expect(result.status == 1)
  }

  @Test("exits with 1 for a missing path even when --strict finds violations")
  func missingPathTakesPrecedenceOverStrict() throws {
    let root = try makeTree(["a.md": "これはテストです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let strict = try runMDLint(["--strict", "a.md"], in: root)
    let result = try runMDLint(["--strict", "typo.md", "a.md"], in: root)

    #expect(strict.status == 2)
    #expect(result.stdout == strict.stdout)
    #expect(result.status == 1)
  }

  @Test("still fixes the files that exist when another path is missing")
  func fixesExistingFilesDespiteMissingPath() throws {
    let root = try makeTree(["a.md": "これはテストです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--fix", "typo.md", "a.md"], in: root)

    let fixed = try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8)
    #expect(fixed == "これはテストです。\n")
    #expect(result.status == 1)
  }

  @Test("warns about a file that is not valid UTF-8 and lints the rest")
  func warnsAboutNonUTF8File() throws {
    let root = try makeTree(["a.md": "これはテストです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let baseline = try runMDLint(["."], in: root)

    // "あいう" in Shift_JIS, which is not a valid UTF-8 byte sequence.
    let shiftJIS = Data([0x82, 0xA0, 0x82, 0xA2, 0x82, 0xA4, 0x0A])
    try shiftJIS.write(to: root.appendingPathComponent("sjis.md"))

    let result = try runMDLint(["."], in: root)

    let warnings = result.stderr.split(separator: "\n")
    #expect(warnings.count == 1)
    #expect(result.stderr.hasPrefix("warning: Skipping "))
    #expect(result.stderr.hasSuffix("sjis.md: the file could not be read as UTF-8\n"))
    #expect(result.stdout == baseline.stdout)
    #expect(result.status == baseline.status)
  }

  @Test("rewrites a file only when --fix is given")
  func rewritesFileOnlyWithFix() throws {
    let original = "これはテストです.\n"
    let root = try makeTree(["a.md": original])
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("a.md")

    let dryRun = try runMDLint(["a.md"], in: root)
    #expect(dryRun.stderr.isEmpty)
    #expect(try String(contentsOf: file, encoding: .utf8) == original)

    let fixing = try runMDLint(["--fix", "a.md"], in: root)
    #expect(fixing.stderr.isEmpty)
    #expect(try String(contentsOf: file, encoding: .utf8) != original)
  }

  // The superuser can write into a read-only directory, so the failure cannot be provoked.
  @Test("warns when fixes cannot be written back", .enabled(if: getuid() != 0))
  func warnsWhenFixesCannotBeWritten() throws {
    let original = "これはテストです.\n"
    let root = try makeTree(["locked/a.md": original])
    let directory = root.appendingPathComponent("locked")
    let file = directory.appendingPathComponent("a.md")
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: directory.path)
      try? FileManager.default.removeItem(at: root)
    }

    let dryRun = try runMDLint(["locked/a.md"], in: root)

    // An atomic write replaces the file, which a read-only directory forbids.
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
    let result = try runMDLint(["--fix", "locked/a.md"], in: root)

    let warnings = result.stderr.split(separator: "\n")
    #expect(warnings.count == 1)
    #expect(result.stderr.hasPrefix("warning: Could not write fixes to "))
    #expect(result.stderr.contains("locked/a.md: "))
    #expect(result.stdout == dryRun.stdout)
    #expect(result.status == dryRun.status)
    #expect(try String(contentsOf: file, encoding: .utf8) == original)
  }

  @Test(
    "prints plain text diagnostics by default and for --format text",
    arguments: [[], ["--format", "text"], ["--format", "TEXT"]])
  func printsTextDiagnostics(formatArguments: [String]) throws {
    let root = try makeTree(["s.md": "これはテストです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(formatArguments + ["s.md"], in: root)

    let lines = result.stdout.split(separator: "\n")
    #expect(result.status == 0)
    #expect(!lines.isEmpty)
    #expect(lines.allSatisfy { !$0.hasPrefix("::") })
  }

  @Test(
    "prints workflow commands for --format gha, whatever the case",
    arguments: ["gha", "GHA", "Gha"])
  func printsWorkflowCommands(format: String) throws {
    let root = try makeTree(["s.md": "これはテストです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", format, "s.md"], in: root)

    let lines = result.stdout.split(separator: "\n")
    #expect(result.status == 0)
    #expect(!lines.isEmpty)
    #expect(lines.allSatisfy { $0.hasPrefix("::") })
  }

  @Test("rejects an unknown --format value with a usage error")
  func rejectsUnknownFormat() throws {
    let root = try makeTree(["s.md": "これはテストです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", "xml", "s.md"], in: root)

    #expect(result.status == 64)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.contains("--format"))
    #expect(result.stderr.contains("xml"))
  }

  // MARK: Configuration file

  @Test("runs only the rules listed in an array configuration")
  func runsOnlyRulesListedInArrayConfiguration() throws {
    let root = try makeTree([
      "s.md": "これは Test です.\n",
      "config.json": "[\"ja.period.prefer-fullwidth\", \"ja.comma.max-three\", \"no.such-rule\"]",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--config", "config.json", "s.md"], in: root)

    let lines = result.stdout.split(separator: "\n")
    #expect(result.status == 0)
    #expect(lines.count == 1)
    #expect(lines.first?.contains("[ja.period.prefer-fullwidth]") == true)
    #expect(result.stderr == "warning: Ignoring unknown rule identifiers: no.such-rule\n")
  }

  @Test("applies the options and severities of an object configuration")
  func appliesObjectConfiguration() throws {
    let config = """
      {
        "rules": {
          "ja.comma.max-count": { "max": 1, "severity": "error" },
          "ja.sentence.max-length": { "max": 5, "severity": "info" },
          "ja.spacing.no-space-between-japanese-and-english": false
        }
      }
      """
    let root = try makeTree(["s.md": "これは Test で、長く、続きます.\n", "config.json": config])
    defer { try? FileManager.default.removeItem(at: root) }

    let text = try runMDLint(["--config", "config.json", "s.md"], in: root)
    let gha = try runMDLint(["--config", "config.json", "--format", "gha", "s.md"], in: root)

    let textLines = text.stdout.split(separator: "\n").map(String.init)
    #expect(text.status == 0)
    #expect(text.stderr.isEmpty)
    #expect(textLines.count == 3)
    #expect(textLines.contains { $0.hasPrefix("[ERROR]") && $0.contains("[ja.comma.max-count]") })
    #expect(
      textLines.contains { $0.hasPrefix("[INFO]") && $0.contains("[ja.sentence.max-length]") })
    #expect(
      textLines.contains {
        $0.hasPrefix("[WARNING]") && $0.contains("[ja.period.prefer-fullwidth]")
      }
    )

    let ghaLines = gha.stdout.split(separator: "\n").map(String.init)
    #expect(ghaLines.count == 3)
    #expect(ghaLines.filter { $0.hasPrefix("::error ") }.count == 1)
    #expect(ghaLines.filter { $0.hasPrefix("::notice ") }.count == 1)
    #expect(ghaLines.filter { $0.hasPrefix("::warning ") }.count == 1)
  }

  @Test("warns about options that a rule does not accept")
  func warnsAboutUnknownOptions() throws {
    let root = try makeTree([
      "s.md": "これはテストです。\n",
      "config.json": "{\"rules\": {\"ja.kana.no-halfwidth\": {\"max\": 3, \"limit\": 1}}}",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--config", "config.json", "s.md"], in: root)

    #expect(result.status == 0)
    #expect(
      result.stderr == "warning: Ignoring unknown options of ja.kana.no-halfwidth: limit, max\n")
  }

  @Test(
    "lets --politeness-style override the configuration file",
    arguments: [
      ([String](), "です"), (["--politeness-style", "desumasu"], "である"),
      (["--politeness-style", "auto"], ""),
    ])
  func politenessStyleOptionOverridesConfiguration(arguments: [String], reported: String) throws {
    let root = try makeTree([
      "s.md": "これはテストです。\n\nこれはテストである。\n",
      "config.json": "{\"rules\": {\"ja.style.no-mix-dearu-desumasu\": {\"style\": \"dearu\"}}}",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(arguments + ["--config", "config.json", "s.md"], in: root)

    let lines = result.stdout.split(separator: "\n").filter { $0.contains("[ja.style.") }
    #expect(result.status == 0)
    if reported.isEmpty {
      // Neither style is in the majority, so `auto` reports nothing.
      #expect(lines.isEmpty)
    } else {
      #expect(lines.count == 1)
      #expect(lines.first?.contains(reported == "です" ? "s.md:1:" : "s.md:3:") == true)
    }
  }

  @Test("reports and fixes the variants of the terms in the configuration file")
  func fixesRegisteredTerms() throws {
    let config = """
      {
        "rules": {
          "ja.term.prefer-registered": {
            "terms": [
              { "expected": "サーバー", "variants": ["サーバ"] },
              { "expected": "ユーザー", "variants": ["ユーザ", "ユーザ-"] }
            ]
          }
        }
      }
      """
    let content = "ユーザ-が `サーバ` でサーバーとサーバを起動する。\n"
    let root = try makeTree(["s.md": content, "config.json": config])
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("s.md")

    let reported = try runMDLint(["--config", "config.json", "--strict", "s.md"], in: root)
    let unchanged = try String(contentsOf: file, encoding: .utf8)
    let fixing = try runMDLint(["--config", "config.json", "--strict", "--fix", "s.md"], in: root)
    let fixed = try String(contentsOf: file, encoding: .utf8)

    let lines = reported.stdout.split(separator: "\n")
    #expect(reported.status == 2)
    #expect(lines.count == 2)
    #expect(lines.allSatisfy { $0.contains("[ja.term.prefer-registered]") })
    #expect(lines.first?.contains("s.md:1:1") == true)
    #expect(lines.last?.contains("s.md:1:19") == true)
    #expect(unchanged == content)
    #expect(fixing.status == 0)
    #expect(fixed == "ユーザーが `サーバ` でサーバーとサーバーを起動する。\n")
  }

  @Test(
    "rejects an invalid configuration file with a usage error",
    arguments: [
      (
        "{\"rules\": {\"ja.term.prefer-registered\": {\"terms\": [{\"expected\": \"サーバー\", \"variants\": [\"サーバー\"]}]}}}",
        "as both an expected spelling and a variant"
      ),
      (
        "{\"rules\": {\"ja.term.prefer-registered\": {\"terms\": {\"サーバー\": [\"サーバ\"]}}}}",
        "must be an array of objects"
      ),
      ("{\"rules\": {\"ja.comma.max-count\": {\"max\": 0}}}", "must be an integer of 1 or more"),
      ("{\"rules\": {\"ja.kana.no-halfwidth\": {\"severity\": \"fatal\"}}}", "\"severity\""),
      ("{\"rule\": {}}", "unknown key \"rule\""),
      ("\"ja.kana.no-halfwidth\"", "expected an array of rule identifiers or an object"),
      ("{", "is not valid JSON"),
    ])
  func rejectsInvalidConfiguration(config: String, message: String) throws {
    let root = try makeTree(["s.md": "これはテストです.\n", "config.json": config])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--config", "config.json", "s.md"], in: root)

    #expect(result.status == 64)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.contains("config.json"))
    #expect(result.stderr.contains(message))
  }

  @Test("keeps the exit codes independent of severity")
  func exitCodesDoNotDependOnSeverity() throws {
    let root = try makeTree([
      "s.md": "これはテストです.\n",
      "error.json": "{\"rules\": {\"ja.period.prefer-fullwidth\": {\"severity\": \"error\"}}}",
      "info.json": "{\"rules\": {\"ja.period.prefer-fullwidth\": {\"severity\": \"info\"}}}",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(try runMDLint(["--config", "error.json", "s.md"], in: root).status == 0)
    #expect(try runMDLint(["--config", "info.json", "--strict", "s.md"], in: root).status == 2)
  }
}

/// A file with one violation, of `ja.period.prefer-fullwidth`.
private let violating = "これはテストです.\n"

/// Turns off the only rule that `violating` breaks.
private let periodRuleOff = "{\"rules\": {\"ja.period.prefer-fullwidth\": false}}"

/// The files that have diagnostics in the output, relative to `root`.
private func reportedFiles(_ result: CommandResult, under root: URL) -> [String] {
  let marker = root.lastPathComponent + "/"
  let files = result.stdout.split(separator: "\n").compactMap { line -> String? in
    guard let range = line.range(of: marker) else { return nil }
    return line[range.upperBound...].split(separator: ":").first.map(String.init)
  }
  return Set(files).sorted()
}

@Suite("mdlint-ja command: finding the configuration file")
struct MDLintCommandDiscoveryTests {
  @Test("uses .mdlint.json from the current directory")
  func usesFileInCurrentDirectory() throws {
    let root = try makeTree(["s.md": violating, ".mdlint.json": periodRuleOff])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["s.md"], in: root)

    #expect(result.status == 0)
    #expect(result.stderr.isEmpty)
    #expect(result.stdout.contains("No rule violations"))
  }

  @Test("uses .mdlint.json from a parent directory", arguments: [["s.md"], [], ["."], ["../.."]])
  func usesFileInParentDirectory(arguments: [String]) throws {
    let root = try makeTree(["docs/guide/s.md": violating, ".mdlint.json": periodRuleOff])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(arguments, in: root.appendingPathComponent("docs/guide"))

    #expect(result.status == 0)
    #expect(result.stderr.isEmpty)
    #expect(result.stdout.contains("No rule violations"))
  }

  @Test("uses the nearest .mdlint.json and does not merge it with the ones above")
  func usesNearestFile() throws {
    let root = try makeTree([
      "docs/s.md": "これは Test です.\n",
      ".mdlint.json": periodRuleOff,
      "docs/.mdlint.json":
        "{\"rules\": {\"ja.spacing.no-space-between-japanese-and-english\": false}}",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let nearest = try runMDLint(["s.md"], in: root.appendingPathComponent("docs"))
    let fromRoot = try runMDLint(["docs/s.md"], in: root)

    // The file is chosen by the current directory, not by the linted file.
    #expect(nearest.stdout.contains("[ja.period.prefer-fullwidth]"))
    #expect(!nearest.stdout.contains("[ja.spacing."))
    #expect(!fromRoot.stdout.contains("[ja.period.prefer-fullwidth]"))
    #expect(fromRoot.stdout.contains("[ja.spacing."))
  }

  @Test("runs every rule with its defaults when there is no configuration file")
  func runsDefaultsWithoutFile() throws {
    let root = try makeTree(["docs/s.md": violating, "mdlint.json": periodRuleOff])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--strict"], in: root.appendingPathComponent("docs"))
    let withoutDiscovery = try runMDLint(
      ["--strict", "--no-config"], in: root.appendingPathComponent("docs"))

    #expect(result.status == 2)
    #expect(result.stderr.isEmpty)
    #expect(result.stdout.contains("[ja.period.prefer-fullwidth]"))
    #expect(result.stdout == withoutDiscovery.stdout)
  }

  @Test("lets --config take precedence over .mdlint.json")
  func configOptionTakesPrecedence() throws {
    let root = try makeTree([
      "s.md": "これは Test です.\n",
      ".mdlint.json": periodRuleOff,
      "other.json": "[\"ja.period.prefer-fullwidth\"]",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let discovered = try runMDLint(["s.md"], in: root)
    let explicit = try runMDLint(["--config", "other.json", "s.md"], in: root)

    #expect(!discovered.stdout.contains("[ja.period.prefer-fullwidth]"))
    #expect(discovered.stdout.contains("[ja.spacing."))
    let lines = explicit.stdout.split(separator: "\n")
    #expect(lines.count == 1)
    #expect(lines.first?.contains("[ja.period.prefer-fullwidth]") == true)
  }

  @Test("does not fall back to .mdlint.json when the --config file is missing")
  func missingConfigOptionFileIsAnError() throws {
    let root = try makeTree(["s.md": violating, ".mdlint.json": periodRuleOff])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--config", "typo.json", "s.md"], in: root)

    #expect(result.status == 64)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.contains("Configuration file not found at typo.json"))
  }

  @Test("ignores .mdlint.json with --no-config")
  func noConfigIgnoresFile() throws {
    let root = try makeTree([
      "s.md": violating, "vendor/v.md": violating,
      ".mdlint.json":
        "{\"rules\": {\"ja.period.prefer-fullwidth\": false}, \"exclude\": [\"vendor\"]}",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--no-config"], in: root)

    #expect(result.status == 0)
    #expect(result.stderr.isEmpty)
    #expect(reportedFiles(result, under: root) == ["s.md", "vendor/v.md"])
  }

  @Test("does not read an invalid .mdlint.json with --no-config")
  func noConfigSkipsInvalidFile() throws {
    let root = try makeTree(["s.md": violating, ".mdlint.json": "{"])
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(try runMDLint(["s.md"], in: root).status == 64)
    #expect(try runMDLint(["--no-config", "s.md"], in: root).status == 0)
  }

  @Test("rejects --config together with --no-config")
  func rejectsConfigWithNoConfig() throws {
    let root = try makeTree(["s.md": violating, "config.json": periodRuleOff])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--config", "config.json", "--no-config", "s.md"], in: root)

    #expect(result.status == 64)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.contains("--config and --no-config cannot be used together"))
  }

  @Test("names the discovered file when it is not valid")
  func namesInvalidDiscoveredFile() throws {
    let root = try makeTree(["docs/s.md": violating, ".mdlint.json": "{\"exclude\": \"vendor\"}"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["s.md"], in: root.appendingPathComponent("docs"))

    #expect(result.status == 64)
    #expect(result.stdout.isEmpty)
    #expect(result.stderr.contains("\(root.lastPathComponent)/.mdlint.json is not valid"))
    #expect(result.stderr.contains("\"exclude\" must be an array of path patterns"))
  }

  @Test("still warns about unknown rules in a discovered file")
  func warnsAboutUnknownRulesInDiscoveredFile() throws {
    let root = try makeTree([
      "s.md": "これはテストです。\n", ".mdlint.json": "{\"rules\": {\"no.such-rule\": false}}",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["s.md"], in: root)

    #expect(result.status == 0)
    #expect(result.stderr == "warning: Ignoring unknown rule identifiers: no.such-rule\n")
  }
}

@Suite("mdlint-ja command: excluded files")
struct MDLintCommandExcludeTests {
  private static let tree: [String: String] = [
    ".mdlint.json": "{\"exclude\": [\"vendor/**\", \"CHANGELOG.md\", \"**/draft-*.md\"]}",
    "README.md": violating,
    "CHANGELOG.md": violating,
    "vendor/v.md": violating,
    "vendor/deep/w.md": violating,
    "docs/CHANGELOG.md": violating,
    "docs/a.md": violating,
    "docs/draft-1.md": violating,
    "docs/draft-2.md": violating,
    "docs/z.md": violating,
    "docs/vendor/kept.md": violating,
    "docs/sub/draft-3.md": violating,
    "docs/sub/s.md": violating,
  ]

  private static let kept = [
    "README.md", "docs/CHANGELOG.md", "docs/a.md", "docs/sub/s.md", "docs/vendor/kept.md",
    "docs/z.md",
  ]

  @Test("skips the files that match exclude while walking directories")
  func skipsExcludedFiles() throws {
    let root = try makeTree(Self.tree)
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint([], in: root)
    let everything = try runMDLint(["--no-config"], in: root)

    #expect(result.status == 0)
    #expect(result.stderr.isEmpty)
    #expect(reportedFiles(result, under: root) == Self.kept)
    #expect(
      reportedFiles(everything, under: root)
        == Self.tree.keys.filter { $0.hasSuffix(".md") }.sorted())
  }

  @Test("matches the patterns from the directory of the file, wherever the command runs")
  func matchesFromDirectoryOfConfigurationFile() throws {
    let root = try makeTree(Self.tree)
    defer { try? FileManager.default.removeItem(at: root) }

    let fromSubdirectory = try runMDLint(["../.."], in: root.appendingPathComponent("docs/sub"))
    let docsOnly = try runMDLint([], in: root.appendingPathComponent("docs"))

    #expect(reportedFiles(fromSubdirectory, under: root) == Self.kept)
    #expect(reportedFiles(docsOnly, under: root) == Self.kept.filter { $0.hasPrefix("docs/") })
  }

  @Test("matches the patterns from the directory of the file given by --config")
  func matchesFromDirectoryOfConfigOption() throws {
    let root = try makeTree([
      "conf/lint.json": "{\"exclude\": [\"docs\"]}",
      "conf/docs/c.md": violating,
      "conf/kept.md": violating,
      "docs/d.md": violating,
    ])
    defer { try? FileManager.default.removeItem(at: root) }
    let expected = ["conf/kept.md", "docs/d.md"]

    let relative = try runMDLint(["--config", "conf/lint.json"], in: root)
    let absolute = try runMDLint(
      ["--config", root.appendingPathComponent("conf/lint.json").path], in: root)
    let elsewhere = try runMDLint(
      ["--config", "../conf/lint.json", ".."], in: root.appendingPathComponent("docs"))

    #expect(reportedFiles(relative, under: root) == expected)
    #expect(reportedFiles(absolute, under: root) == expected)
    #expect(reportedFiles(elsewhere, under: root) == expected)
  }

  @Test("skips an excluded file or directory that is named as an argument, without a warning")
  func skipsExcludedArguments() throws {
    let root = try makeTree(Self.tree)
    defer { try? FileManager.default.removeItem(at: root) }

    let excludedOnly = try runMDLint(
      ["--strict", "CHANGELOG.md", "vendor", "vendor/deep/w.md", "docs/draft-1.md"], in: root)
    let mixed = try runMDLint(["--strict", "CHANGELOG.md", "README.md", "vendor/v.md"], in: root)

    #expect(excludedOnly.status == 0)
    #expect(excludedOnly.stderr.isEmpty)
    #expect(excludedOnly.stdout.contains("No rule violations"))
    #expect(mixed.status == 2)
    #expect(mixed.stderr.isEmpty)
    #expect(reportedFiles(mixed, under: root) == ["README.md"])
  }

  @Test("does not fix excluded files")
  func doesNotFixExcludedFiles() throws {
    let root = try makeTree(Self.tree)
    defer { try? FileManager.default.removeItem(at: root) }

    _ = try runMDLint(["--fix", ".", "CHANGELOG.md", "vendor/v.md"], in: root)

    for path in Self.tree.keys where path.hasSuffix(".md") {
      let content = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
      #expect((content == violating) == !Self.kept.contains(path), "\(path)")
    }
  }

  @Test("still reports a missing path that matches exclude")
  func reportsMissingExcludedPath() throws {
    let root = try makeTree(["a.md": violating, ".mdlint.json": "{\"exclude\": [\"gone.md\"]}"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["gone.md", "a.md"], in: root)

    #expect(result.status == 1)
    #expect(result.stderr == "error: gone.md: no such file or directory\n")
  }

  @Test("matches a file name whether it is stored composed or decomposed")
  func matchesDecomposedFileName() throws {
    let root = try makeTree([
      ".mdlint.json": "{\"exclude\": [\"ガイド.md\"]}",
      "カ\u{3099}イト\u{3099}.md": violating,
      "a.md": violating,
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(reportedFiles(try runMDLint([], in: root), under: root) == ["a.md"])
  }
}

// MARK: - JSON output

/// The shape that `--format json` promises.
private struct JSONOutput: Decodable {
  struct Entry: Decodable {
    struct Fix: Decodable, Equatable {
      var description: String
      var line: Int
      var column: Int
      var endLine: Int
      var endColumn: Int
      var replacement: String
    }

    var file: String
    var line: Int
    var column: Int
    var rule: String
    var severity: String
    var message: String
    var fix: Fix?
  }

  var diagnostics: [Entry]

  init(_ result: CommandResult) throws {
    self = try JSONDecoder().decode(JSONOutput.self, from: Data(result.stdout.utf8))
  }
}

@Suite("mdlint-ja command: JSON output")
struct MDLintCommandJSONTests {
  @Test("prints the diagnostics as one JSON object")
  func printsDiagnosticsAsJSON() throws {
    let root = try makeTree(["docs/a.md": "本文です。\n\n終わりです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", "json", "docs"], in: root)
    let entry = try #require(try JSONOutput(result).diagnostics.first)

    #expect(result.status == 0)
    #expect(result.stderr.isEmpty)
    #expect(result.stdout.hasSuffix("}\n"))
    #expect(try JSONOutput(result).diagnostics.count == 1)
    #expect(entry.file.hasPrefix("/"))
    #expect(entry.file.hasSuffix("/docs/a.md"))
    #expect(entry.line == 3)
    #expect(entry.column == 6)
    #expect(entry.rule == "ja.period.prefer-fullwidth")
    #expect(entry.severity == "warning")
    #expect(entry.message.contains("。"))
    let fix = try #require(entry.fix)
    #expect(fix.line == 3)
    #expect(fix.column == 6)
    #expect(fix.endLine == 3)
    #expect(fix.endColumn == 7)
    #expect(fix.replacement == "。")
    #expect(!fix.description.isEmpty)
  }

  @Test("uses exactly the documented keys")
  func usesTheDocumentedKeys() throws {
    let root = try makeTree(["a.md": "終わりです.\n\n一つ、二つ、三つ、四つ、五つです。\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", "json", "a.md"], in: root)
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
    let entries = try #require(object["diagnostics"] as? [[String: Any]])

    #expect(Set(object.keys) == ["diagnostics"])
    #expect(entries.count == 2)
    // The period can be fixed, the number of commas cannot.
    #expect(
      Set(entries[0].keys) == ["file", "line", "column", "rule", "severity", "message", "fix"])
    #expect(Set(entries[1].keys) == ["file", "line", "column", "rule", "severity", "message"])
    #expect(entries[1]["rule"] as? String == "ja.comma.max-count")
    let fix = try #require(entries[0]["fix"] as? [String: Any])
    #expect(
      Set(fix.keys) == ["description", "line", "column", "endLine", "endColumn", "replacement"])
  }

  @Test("prints an empty list when there is nothing to report")
  func printsEmptyListForCleanRun() throws {
    let root = try makeTree(["clean.md": "これはテストです。\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", "json", "--strict", "clean.md"], in: root)

    #expect(try JSONOutput(result).diagnostics.isEmpty)
    #expect(!result.stdout.contains("No rule violations"))
    #expect(result.status == 0)
  }

  @Test("orders the diagnostics by file, line, and column")
  func ordersDiagnostics() throws {
    let root = try makeTree([
      "b.md": "終わりです.\n", "a.md": "一行目です.\n\nこれは Test です.\n",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let entries = try JSONOutput(try runMDLint(["--format", "json", "b.md", "a.md"], in: root))
      .diagnostics
    let positions = entries.map {
      "\(URL(fileURLWithPath: $0.file).lastPathComponent):\($0.line):\($0.column)"
    }

    #expect(positions == ["a.md:1:6", "a.md:3:4", "a.md:3:9", "a.md:3:12", "b.md:1:6"])
  }

  @Test("reports the severity from the configuration file")
  func reportsConfiguredSeverity() throws {
    let root = try makeTree([
      ".mdlint.json": "{\"rules\": {\"ja.period.prefer-fullwidth\": {\"severity\": \"error\"}}}",
      "a.md": "終わりです.\n",
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let entries = try JSONOutput(try runMDLint(["--format", "json"], in: root)).diagnostics

    #expect(entries.map(\.severity) == ["error"])
  }

  @Test("keeps standard output parseable when a path is missing or a file is skipped")
  func keepsOutputParseableWithWarnings() throws {
    let root = try makeTree(["a.md": "終わりです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([0xFF, 0xFE, 0xFD]).write(to: root.appendingPathComponent("binary.md"))

    let result = try runMDLint(["--format", "json", "typo.md", "a.md", "binary.md"], in: root)

    #expect(try JSONOutput(result).diagnostics.map(\.rule) == ["ja.period.prefer-fullwidth"])
    #expect(result.stderr.contains("error: typo.md: no such file or directory"))
    #expect(result.stderr.contains("could not be read as UTF-8"))
    #expect(result.status == 1)
  }

  @Test("prints an empty list and fails when every path is missing")
  func printsEmptyListWhenEveryPathIsMissing() throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", "json", "typo.md"], in: root)

    #expect(try JSONOutput(result).diagnostics.isEmpty)
    #expect(result.status == 1)
  }

  @Test("exits with 2 under --strict, as the other formats do")
  func keepsStrictExitCode() throws {
    let root = try makeTree(["a.md": "終わりです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", "json", "--strict", "a.md"], in: root)

    #expect(try JSONOutput(result).diagnostics.count == 1)
    #expect(result.status == 2)
  }

  @Test("reports what is left after --fix")
  func reportsRemainingDiagnosticsAfterFix() throws {
    let root = try makeTree(["a.md": "終わりです.\n\n一つ、二つ、三つ、四つ、五つです。\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", "json", "--fix", "a.md"], in: root)

    #expect(try JSONOutput(result).diagnostics.map(\.rule) == ["ja.comma.max-count"])
    #expect(
      try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8)
        == "終わりです。\n\n一つ、二つ、三つ、四つ、五つです。\n")
  }

  @Test("accepts the format name in any case", arguments: ["json", "JSON", "Json"])
  func acceptsFormatNameInAnyCase(format: String) throws {
    let root = try makeTree(["a.md": "終わりです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(["--format", format, "a.md"], in: root)

    #expect(try JSONOutput(result).diagnostics.count == 1)
  }
}

// MARK: - Standard input

@Suite("mdlint-ja command: standard input")
struct MDLintCommandStandardInputTests {
  /// One violation that `--fix` removes and one that it cannot.
  private static let mixed = "終わりです.\n\n一つ、二つ、三つ、四つ、五つです。\n"
  private static let mixedFixed = "終わりです。\n\n一つ、二つ、三つ、四つ、五つです。\n"

  private func run(_ arguments: [String], in root: URL, input: String) throws -> CommandResult {
    try runMDLint(arguments, in: root, input: Data(input.utf8))
  }

  @Test("lints the text from standard input and names it <stdin>")
  func lintsStandardInput() throws {
    let root = try makeTree(["a.md": Self.mixed])
    defer { try? FileManager.default.removeItem(at: root) }

    let fromFile = try runMDLint(["a.md"], in: root)
    let result = try run(["--stdin"], in: root, input: Self.mixed)

    let lines = result.stdout.split(separator: "\n")
    #expect(lines.count == 2)
    #expect(lines.first?.hasPrefix("[WARNING] <stdin>:1:6 [ja.period.prefer-fullwidth] ") == true)
    #expect(lines.last?.contains(" <stdin>:3:") == true)
    #expect(lines.last?.contains("[ja.comma.max-count]") == true)
    #expect(lines.count == fromFile.stdout.split(separator: "\n").count)
    #expect(result.stderr.isEmpty)
    #expect(result.status == 0)
  }

  @Test(
    "says that there are no violations for clean or empty input", arguments: ["これはテストです。\n", ""])
  func reportsCleanInput(input: String) throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try run(["--stdin", "--strict"], in: root, input: input)

    #expect(result.stdout.contains("No rule violations"))
    #expect(result.status == 0)
  }

  @Test("reports the name from --stdin-filename without reading that file")
  func reportsStandardInputFilename() throws {
    let root = try makeTree(["docs/a.md": "これはテストです。\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let existing = try run(
      ["--stdin", "--stdin-filename", "docs/a.md"], in: root, input: Self.mixed)
    let missing = try run(
      ["--stdin", "--stdin-filename", "docs/new.md"], in: root, input: Self.mixed)

    #expect(existing.stdout.split(separator: "\n").count == 2)
    #expect(existing.stdout.contains("/docs/a.md:1:6 [ja.period.prefer-fullwidth]"))
    #expect(!existing.stdout.contains("<stdin>"))
    #expect(missing.stdout.contains("/docs/new.md:1:6 [ja.period.prefer-fullwidth]"))
    #expect(missing.stderr.isEmpty)
    #expect(missing.status == 0)
  }

  @Test("lints the input whatever the extension of --stdin-filename is")
  func lintsWhateverTheExtension() throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try run(["--stdin", "--stdin-filename", "notes.txt"], in: root, input: Self.mixed)

    #expect(result.stdout.split(separator: "\n").count == 2)
  }

  @Test("exits with 2 under --strict when violations are found")
  func keepsStrictExitCode() throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(try run(["--stdin", "--strict"], in: root, input: Self.mixed).status == 2)
  }

  @Test("prints the diagnostics as JSON with --format json")
  func printsJSON() throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let unnamed = try JSONOutput(
      try run(["--stdin", "--format", "json"], in: root, input: Self.mixed))
    let named = try JSONOutput(
      try run(
        ["--stdin", "--stdin-filename", "a.md", "--format", "json"], in: root, input: Self.mixed))

    #expect(unnamed.diagnostics.map(\.file) == ["<stdin>", "<stdin>"])
    #expect(
      unnamed.diagnostics.map(\.rule) == ["ja.period.prefer-fullwidth", "ja.comma.max-count"])
    #expect(named.diagnostics.allSatisfy { $0.file.hasPrefix("/") && $0.file.hasSuffix("/a.md") })
  }

  @Test("applies the configuration file found from the current directory")
  func appliesDiscoveredConfiguration() throws {
    let root = try makeTree([
      ".mdlint.json": "{\"rules\": {\"ja.period.prefer-fullwidth\": false}}"
    ])
    defer { try? FileManager.default.removeItem(at: root) }

    let discovered = try run(["--stdin"], in: root, input: Self.mixed)
    let ignored = try run(["--stdin", "--no-config"], in: root, input: Self.mixed)

    #expect(discovered.stdout.split(separator: "\n").count == 1)
    #expect(discovered.stdout.contains("[ja.comma.max-count]"))
    #expect(ignored.stdout.split(separator: "\n").count == 2)
  }

  // MARK: --fix

  @Test("prints the fixed text to standard output and the rest to standard error with --fix")
  func printsFixedText() throws {
    let root = try makeTree(["a.md": "そのままです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try run(
      ["--stdin", "--stdin-filename", "a.md", "--fix"], in: root, input: Self.mixed)

    #expect(result.stdout == Self.mixedFixed)
    let reported = result.stderr.split(separator: "\n")
    #expect(reported.count == 1)
    #expect(reported.first?.contains("/a.md:3:") == true)
    #expect(reported.first?.contains("[ja.comma.max-count]") == true)
    #expect(result.status == 0)
    // The file that gives the name is neither read nor rewritten.
    #expect(
      try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8)
        == "そのままです.\n")
  }

  @Test("prints only the text when --fix leaves nothing to report")
  func printsOnlyTextWhenEverythingIsFixed() throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let fixable = try run(["--stdin", "--fix", "--strict"], in: root, input: "終わりです.\n")
    let clean = try run(["--stdin", "--fix", "--strict"], in: root, input: "終わりです。\n")

    for result in [fixable, clean] {
      #expect(result.stdout == "終わりです。\n")
      #expect(result.stderr.isEmpty)
      #expect(result.status == 0)
    }
  }

  @Test("exits with 2 under --strict when --fix leaves violations")
  func strictFailsForRemainingViolations() throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try run(["--stdin", "--fix", "--strict"], in: root, input: Self.mixed)

    #expect(result.stdout == Self.mixedFixed)
    #expect(result.status == 2)
  }

  @Test("writes the diagnostics of --fix to standard error in the chosen format")
  func writesRemainingDiagnosticsInChosenFormat() throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try run(["--stdin", "--fix", "--format", "gha"], in: root, input: Self.mixed)

    #expect(result.stdout == Self.mixedFixed)
    #expect(result.stderr.hasPrefix("::warning file=<stdin>,line=3,"))
  }

  @Test(
    "keeps the bytes that the fixes do not touch",
    arguments: [
      ("これは Test です", "これはTestです"),
      ("一行目です.\r\n二行目です.\r\n", "一行目です。\r\n二行目です。\r\n"),
      ("", ""),
      ("```\nこれは Test です.\n```\n", "```\nこれは Test です.\n```\n"),
    ])
  func keepsUntouchedBytes(input: String, expected: String) throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try run(["--stdin", "--fix"], in: root, input: input)

    #expect(Data(result.stdout.utf8) == Data(expected.utf8))
  }

  // MARK: Excluded names

  @Test("passes the input through when --stdin-filename matches exclude")
  func passesExcludedInputThrough() throws {
    let root = try makeTree([".mdlint.json": "{\"exclude\": [\"vendor/**\"]}"])
    defer { try? FileManager.default.removeItem(at: root) }

    let arguments = ["--stdin", "--stdin-filename", "vendor/v.md", "--strict"]
    let linted = try run(arguments, in: root, input: Self.mixed)
    let json = try run(arguments + ["--format", "json"], in: root, input: Self.mixed)
    let fixed = try run(arguments + ["--fix"], in: root, input: Self.mixed)
    let other = try run(
      ["--stdin", "--stdin-filename", "docs/v.md", "--fix"], in: root, input: Self.mixed)
    let unnamed = try run(["--stdin", "--fix"], in: root, input: Self.mixed)

    #expect(linted.stdout.contains("No rule violations"))
    #expect(linted.status == 0)
    #expect(try JSONOutput(json).diagnostics.isEmpty)
    #expect(fixed.stdout == Self.mixed)
    #expect(fixed.stderr.isEmpty)
    #expect(fixed.status == 0)
    #expect(other.stdout == Self.mixedFixed)
    #expect(unnamed.stdout == Self.mixedFixed)
  }

  // MARK: Errors

  @Test(
    "rejects combinations that have no meaning with a usage error",
    arguments: [
      (["--stdin", "a.md"], "--stdin cannot be used together with paths"),
      (["--stdin-filename", "a.md"], "--stdin-filename requires --stdin"),
      (["--stdin-filename", "a.md", "a.md"], "--stdin-filename requires --stdin"),
      (["--stdin", "--stdin-filename", ""], "--stdin-filename cannot be empty"),
      (["--stdin", "--fix", "--format", "json"], "cannot be used together with --format json"),
    ])
  func rejectsMeaninglessCombinations(arguments: [String], message: String) throws {
    let root = try makeTree(["a.md": "終わりです.\n"])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try run(arguments, in: root, input: "終わりです.\n")

    #expect(result.status == 64)
    #expect(result.stderr.contains(message))
    #expect(result.stdout.isEmpty)
    #expect(
      try String(contentsOf: root.appendingPathComponent("a.md"), encoding: .utf8)
        == "終わりです.\n")
  }

  @Test("fails without output when standard input is not UTF-8", arguments: [[], ["--fix"]])
  func failsForInvalidUTF8(extraArguments: [String]) throws {
    let root = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: root) }

    let result = try runMDLint(
      ["--stdin"] + extraArguments, in: root, input: Data([0xFF, 0xFE, 0xFD]))

    #expect(result.stdout.isEmpty)
    #expect(result.stderr == "error: standard input could not be read as UTF-8\n")
    #expect(result.status == 1)
  }
}
