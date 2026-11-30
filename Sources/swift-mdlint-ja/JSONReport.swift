import Foundation
import MDLintCore

/// What `--format json` prints: the diagnostics of a run as one JSON object.
///
/// The keys are chosen for the output and do not follow the property names of
/// ``Diagnostic``, so that renaming a property does not change what tools
/// read. The object, rather than a bare array, leaves room for more keys.
struct JSONReport: Encodable {
  struct Entry: Encodable {
    struct Fix: Encodable {
      let description: String
      let line: Int
      let column: Int
      let endLine: Int
      let endColumn: Int
      let replacement: String
    }

    let file: String
    let line: Int
    let column: Int
    let rule: String
    let severity: String
    let message: String
    /// Left out of the output when the rule has no fix for the violation.
    let fix: Fix?
  }

  let diagnostics: [Entry]

  init(diagnostics: [Diagnostic]) {
    self.diagnostics = diagnostics.map { diagnostic in
      Entry(
        file: diagnostic.file.path,
        line: diagnostic.line,
        column: diagnostic.column,
        rule: diagnostic.ruleID,
        severity: diagnostic.severity.rawValue,
        message: diagnostic.message,
        fix: diagnostic.fixIt.map {
          Entry.Fix(
            description: $0.description, line: $0.line, column: $0.column, endLine: $0.endLine,
            endColumn: $0.endColumn, replacement: $0.replacement)
        })
    }
  }

  /// Returns the report as JSON text without a trailing line break.
  func encoded() throws -> String {
    let encoder = JSONEncoder()
    // Sorted keys make the output the same on every platform and run.
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(self), as: UTF8.self)
  }
}
