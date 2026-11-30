# Linting text from standard input with ``swift-mdlint-ja``

Use `--stdin` to check or fix text that is not in a file, such as the contents of an editor buffer.

## Overview

With `--stdin`, `mdlint-ja` reads one Markdown document from standard input instead of reading files. Editor extensions and hooks use this to lint text that is not saved yet.

```bash
mdlint-ja --stdin < README.md
git show :README.md | mdlint-ja --stdin --stdin-filename README.md
```

- The input must be UTF-8. Otherwise the command prints an error on standard error and exits with code `1`.
- `--stdin` cannot be combined with paths. The command rejects the combination with a usage error.
- `--strict`, `--format`, `--config`, `--no-config`, and `--politeness-style` work as they do for files.

## Naming the input

Diagnostics name the input `<stdin>`. Give `--stdin-filename` to report a file name instead:

```bash
mdlint-ja --stdin --stdin-filename docs/guide.md < docs/guide.md
```

- A relative name is resolved against the current working directory, and diagnostics show the absolute path, as they do for files.
- The file is neither read nor written. It does not have to exist.
- The input is linted whatever the extension of the name is.
- `--stdin-filename` without `--stdin`, or with an empty name, is a usage error.

## Configuration

The configuration file is found as it is for files: `--config` names it, and otherwise the nearest `.mdlint.json` in the current working directory or its parents is used. The search does not start from the directory of `--stdin-filename`.

When the name given by `--stdin-filename` matches an `exclude` pattern of the configuration file, the input is not linted, just as an excluded file is skipped when it is named as an argument. Nothing is reported, and with `--fix` the input is printed unchanged. Input without a name is never excluded. See <doc:ConfigOption> for the patterns.

## Fixing

With `--fix`, the command prints the fixed text to standard output and writes no file:

```bash
mdlint-ja --stdin --fix < draft.md > fixed.md
```

- Standard output holds the whole text and nothing else, also when there was nothing to fix. A program can replace the original with it.
- The text is printed as it is, without an added line break at the end. Line endings are kept.
- The violations that remain after the fixes are printed on standard error, in the format chosen by `--format`.
- With `--strict`, the exit code is `2` when violations remain. The fixed text is still printed.
- `--stdin --fix` cannot be combined with `--format json`, because standard output already holds the text. The command rejects the combination with a usage error.

When the command exits with code `1` or `64`, for example because the configuration file is not valid, standard output is empty. Check the exit code before replacing anything with the output.
