import ArgumentParser
import Foundation
import MDLintConfig
import MDLintCore
import MDLintRules

@main
struct MDLintCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "mdlint-ja",
    abstract: "Minimal Japanese Markdown linter in Swift."
  )

  enum OutputFormat: String, CaseIterable, ExpressibleByArgument {
    case text
    case gha
    case json

    /// Accepts the value case-insensitively (`--format GHA`).
    init?(argument: String) {
      self.init(rawValue: argument.lowercased())
    }
  }

  @Flag(
    name: [.short, .long],
    help: ArgumentHelp(
      "Attempt to fix fixable violations in-place.",
      discussion: "With --stdin, the fixed text is printed to standard output instead."))
  var fix: Bool = false

  @Option(
    name: [.customLong("format")], help: "Output format: text | gha (GitHub Actions) | json.")
  var format: OutputFormat = .text

  @Flag(name: [.long], help: "Exit with non-zero status code when violations are found.")
  var strict: Bool = false

  @Option(
    name: [.customLong("config")],
    help: ArgumentHelp(
      "Path to a JSON file that chooses the rules, sets their options, and excludes files.",
      discussion:
        "Without this option, the nearest .mdlint.json in the current directory or its parents is used."
    ))
  var configurationPath: String?

  @Flag(
    name: [.customLong("no-config")],
    help: "Do not look for .mdlint.json; run every rule with its default settings.")
  var noConfiguration: Bool = false

  @Option(
    name: [.customLong("politeness-style")],
    help:
      "Preferred Japanese politeness style: auto | desumasu | dearu. Overrides the configuration file."
  )
  var politenessStyle: JapanesePolitenessStyleConsistencyRule.PreferredStyle?

  @Flag(
    name: [.customLong("stdin")],
    help: "Read the Markdown text from standard input instead of from files.")
  var readsStandardInput: Bool = false

  @Option(
    name: [.customLong("stdin-filename")],
    help: ArgumentHelp(
      "The file name to report for the text from standard input.",
      discussion:
        "The name is also matched against the exclude patterns of the configuration file. The file is not read."
    ))
  var standardInputFilename: String?

  @Argument(help: "Markdown files or directories to lint.")
  var paths: [String] = []

  func validate() throws {
    if configurationPath != nil && noConfiguration {
      throw ValidationError("--config and --no-config cannot be used together")
    }
    if readsStandardInput {
      if !paths.isEmpty {
        throw ValidationError("--stdin cannot be used together with paths")
      }
      if standardInputFilename?.isEmpty == true {
        throw ValidationError("--stdin-filename cannot be empty")
      }
      if fix && format == .json {
        throw ValidationError(
          "--stdin --fix prints the fixed text to standard output and cannot be used together with --format json"
        )
      }
    } else if standardInputFilename != nil {
      throw ValidationError("--stdin-filename requires --stdin")
    }
  }

  mutating func run() throws {
    let loader = RuleConfigurationLoader(
      unknownIdentifierHandler: { unknownIdentifiers in
        Self.warn(
          "Ignoring unknown rule identifiers: \(unknownIdentifiers.joined(separator: ", "))")
      },
      unknownOptionHandler: { ruleIdentifier, optionNames in
        Self.warn(
          "Ignoring unknown options of \(ruleIdentifier): \(optionNames.joined(separator: ", "))")
      })

    // `--config` names the file. Otherwise the nearest `.mdlint.json` is
    // used, so that a project is linted the same way from any of its
    // directories.
    var resolvedPath = configurationPath
    if resolvedPath == nil && !noConfiguration {
      resolvedPath = loader.findConfigurationFile(
        from: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
    }

    let configuration: LintConfiguration
    do {
      configuration = try loader.loadConfiguration(
        configurationPath: resolvedPath, politenessStyle: politenessStyle)
    } catch RuleConfigurationLoader.Error.fileNotFound(let path) {
      throw ValidationError("Configuration file not found at \(path)")
    } catch RuleConfigurationLoader.Error.invalidConfiguration(let reason) {
      throw ValidationError("Configuration file at \(resolvedPath ?? "") is not valid: \(reason)")
    } catch is DecodingError {
      throw ValidationError("Configuration file at \(resolvedPath ?? "") is not valid JSON")
    }

    let linter = Linter(rules: configuration.rules)
    if readsStandardInput {
      try lintStandardInput(with: linter, configuration: configuration)
    } else {
      try lintFiles(with: linter, configuration: configuration)
    }
  }

  /// Lints the files that the arguments name and reports to standard output.
  private func lintFiles(with linter: Linter, configuration: LintConfiguration) throws {
    let (urls, missingPaths) = resolveTargets(paths: paths, configuration: configuration)

    var allDiagnostics: [Diagnostic] = []

    for url in urls {
      guard let content = try? String(contentsOf: url, encoding: .utf8) else {
        Self.warn("Skipping \(url.path): the file could not be read as UTF-8")
        continue
      }
      var (diagnostics, fixed) = linter.lint(content: content, fileURL: url, applyFixes: fix)

      if let fixed, fixed != content {
        do {
          try fixed.write(to: url, atomically: true, encoding: .utf8)
          // Report what is left in the rewritten file so that locations match
          // the file on disk and `--strict` only fails for remaining violations.
          diagnostics = linter.lint(content: fixed, fileURL: url, applyFixes: false).0
        } catch {
          Self.warn("Could not write fixes to \(url.path): \(error.localizedDescription)")
        }
      }
      allDiagnostics.append(contentsOf: diagnostics)
    }

    // Not everything that was asked for was linted when a path is missing,
    // so the run cannot claim that there are no violations.
    try report(allDiagnostics, announcingNoViolations: missingPaths.isEmpty, to: .standardOutput)

    // A path that does not exist is most likely a typo. The remaining paths
    // are still linted and reported above, but the run fails so that a
    // mistyped path in a CI job does not pass silently.
    if !missingPaths.isEmpty {
      throw ExitCode.failure
    }

    if strict && !allDiagnostics.isEmpty {
      throw ExitCode(2)
    }
  }

  /// Lints the text from standard input.
  ///
  /// Without `--fix` the diagnostics go to standard output, as they do for
  /// files. With `--fix` standard output carries the fixed text and nothing
  /// else, so that an editor can replace a buffer with it, and what is left
  /// to report goes to standard error.
  private func lintStandardInput(with linter: Linter, configuration: LintConfiguration) throws {
    guard
      let content = String(
        data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)
    else {
      Self.reportError("standard input could not be read as UTF-8")
      throw ExitCode.failure
    }

    let fileURL = standardInputFilename.map { URL(fileURLWithPath: $0) } ?? Self.standardInputURL
    var diagnostics: [Diagnostic] = []
    var output = content

    // An excluded file stays excluded when an editor or a hook pipes it in:
    // it is passed through unchanged and reports nothing.
    let isExcluded = standardInputFilename != nil && configuration.excludes(fileURL)
    if !isExcluded {
      let fixed: String?
      (diagnostics, fixed) = linter.lint(content: content, fileURL: fileURL, applyFixes: fix)
      if let fixed, fixed != content {
        output = fixed
        // As for a file, report what is left after the fixes.
        diagnostics = linter.lint(content: fixed, fileURL: fileURL, applyFixes: false).0
      }
    }

    if fix {
      FileHandle.standardOutput.write(Data(output.utf8))
      try report(diagnostics, announcingNoViolations: false, to: .standardError)
    } else {
      try report(diagnostics, announcingNoViolations: true, to: .standardOutput)
    }

    if strict && !diagnostics.isEmpty {
      throw ExitCode(2)
    }
  }

  /// Stands for standard input in diagnostics when `--stdin-filename` is not
  /// given. Its path reads `<stdin>`.
  private static let standardInputURL = URL(string: "%3Cstdin%3E")!

  /// Writes the diagnostics in the chosen format.
  ///
  /// - Parameters:
  ///   - diagnostics: The diagnostics to write, in any order.
  ///   - announcingNoViolations: Whether the `text` and `gha` formats say so
  ///     when there is nothing to report. The `json` format always writes its
  ///     object, so that the output can be parsed in every case.
  ///   - handle: Where to write.
  private func report(
    _ diagnostics: [Diagnostic], announcingNoViolations: Bool, to handle: FileHandle
  ) throws {
    let sorted = diagnostics.sorted(by: Diagnostic.sorter)
    var lines: [String]

    switch format {
    case .json:
      lines = [try JSONReport(diagnostics: sorted).encoded()]
    case .text:
      lines = sorted.map { TextDiagnosticFormatStyle().format($0) }
    case .gha:
      lines = sorted.map { GHADiagnosticFormatStyle().format($0) }
    }
    if format != .json && sorted.isEmpty && announcingNoViolations {
      lines = ["✨ No rule violations found."]
    }

    guard !lines.isEmpty else { return }
    handle.write(Data((lines.joined(separator: "\n") + "\n").utf8))
  }

  /// Collects the Markdown files to lint.
  ///
  /// Files and directories that the configuration excludes are left out,
  /// whether they are found in a directory or named by an argument. Tools
  /// such as pre-commit hooks pass the changed files as arguments, and the
  /// exclusion has to hold for them too.
  ///
  /// - Returns: The files, and the arguments that name neither a file nor a
  ///   directory.
  private func resolveTargets(paths: [String], configuration: LintConfiguration) -> (
    urls: [URL], missingPaths: [String]
  ) {
    let fm = FileManager.default
    var urls: [URL] = []
    var missingPaths: [String] = []
    var seenPaths: Set<String> = []

    func add(_ url: URL) {
      // The same file can be reached through several arguments (`. README.md`).
      if seenPaths.insert(url.standardizedFileURL.path).inserted {
        urls.append(url)
      }
    }

    let inputs = paths.isEmpty ? ["."] : paths

    for path in inputs {
      let input = URL(fileURLWithPath: path)
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: input.path, isDirectory: &isDir) else {
        Self.reportError("\(path): no such file or directory")
        missingPaths.append(path)
        continue
      }

      if configuration.excludes(input) {
        continue
      }

      if isDir.boolValue {
        // Hidden entries are skipped so that `.build`, `.git`, and similar
        // directories are neither linted nor rewritten by `--fix`.
        let enumerator = fm.enumerator(
          at: input, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        while let file = enumerator?.nextObject() as? URL {
          if configuration.excludes(file) {
            // An excluded directory is not entered at all. For a file the
            // call must not be made: it would skip the rest of the directory
            // that holds the file.
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
              enumerator?.skipDescendants()
            }
          } else if file.pathExtension.lowercased() == "md" {
            add(file)
          }
        }
      } else if input.pathExtension.lowercased() == "md" {
        add(input)
      }
    }
    return (urls, missingPaths)
  }

  private static func warn(_ message: String) {
    FileHandle.standardError.write(Data("warning: \(message)\n".utf8))
  }

  private static func reportError(_ message: String) {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
  }
}

extension JapanesePolitenessStyleConsistencyRule.PreferredStyle: ExpressibleByArgument {}
