# Formatting diagnostics from ``swift-mdlint-ja``

Learn how the `--format` option shapes diagnostic output.

## Overview

`mdlint-ja` produces human-readable diagnostics by default. Supplying `--format` lets you switch between the standard `text` output, a GitHub Actions–friendly `gha` style, and `json` for other tools.

## Usage

```bash
mdlint-ja --format text Docs
mdlint-ja --format gha Docs
mdlint-ja --format json Docs
```

- The option accepts three values: `text` (default), `gha`, and `json`. Any other value is rejected with a usage error.
- The comparison is case-insensitive, so `--format GHA` yields the same result as `--format gha`.

## When to use each format

- **text**: Ideal for local development and continuous integration logs where human-readable output is preferred.
- **gha**: Emits lines that GitHub Actions interprets as workflow annotations, making it easy to surface lint issues inline in pull requests.
- **json**: Emits one JSON object for programs to read, such as editor extensions and review tools.

## JSON output

With `--format json`, standard output holds exactly one JSON object. Its `diagnostics` key lists the violations, ordered by file, line, and column:

```json
{
  "diagnostics": [
    {
      "file": "/work/project/README.md",
      "line": 3,
      "column": 6,
      "rule": "ja.period.prefer-fullwidth",
      "severity": "warning",
      "message": "文末は「。」に統一しましょう（現在: .）。",
      "fix": {
        "description": "末尾の . を「。」に置換",
        "line": 3,
        "column": 6,
        "endLine": 3,
        "endColumn": 7,
        "replacement": "。"
      }
    }
  ]
}
```

| Key | Value |
| --- | --- |
| `file` | The absolute path of the file, as in the other formats. For text from standard input without a name, `<stdin>`. See <doc:StdinOption>. |
| `line`, `column` | Where the violation starts. Both start at `1`, and columns count characters. |
| `rule` | The identifier of the rule. |
| `severity` | `"info"`, `"warning"`, or `"error"`. |
| `message` | The description of the violation. |
| `fix` | The edit that `--fix` would make. The key is absent when the rule has no fix for the violation. |

A `fix` replaces the text from `line` and `column` up to, but not including, `endLine` and `endColumn` with `replacement`. An empty `replacement` deletes the text. The positions use the same numbering as the diagnostic.

What a program can rely on:

- Standard output is valid JSON in every case. A run without violations prints `{"diagnostics": []}`, not the message of the `text` format.
- Warnings and errors about the run itself, such as a skipped file or a path that does not exist, go to standard error.
- Exit codes are the same as for the other formats. See <doc:StrictOption>.
- More keys may be added to the object and to its entries later. The order of the keys and the white space are not part of the format.

With `--fix`, the object lists the violations that remain after the files are rewritten.
