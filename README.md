# goonfig

**Zero-alloc, single-dependency unified config parser (INI, JSON, TOML) for [Goose](https://github.com/aardappel/goose).**

`goonfig` lets Goose applications, games, and CLI tools read `.ini`, `.json`, and `.toml` configuration files through one flat, predictable, heapless API—with exact `line:col` error reporting and zero panics on malformed input.

---

## Features & Goals

* **Pure Goose, zero C dependencies:** Drops directly into any Goose project without external build glue.
* **Zero-heap design:** Uses byte-span offsets (`start`, `len`) into the caller-owned input buffer and an iterative container stack instead of recursive AST trees.
* **Format-agnostic lookups:** Auto-detects format by file extension or content sniffing, and exposes one unified dot-path getter API (`get_str`, `get_int`, `get_float`, `get_bool`, `has_key`).
* **Strict error reporting:** Reports exact `line`, `col`, `offset`, and error code on invalid syntax, bad escapes, invalid UTF-8, or nesting-depth overflow.
* **Layered configs:** Resolve overrides (e.g., user config) on top of base defaults without merging DOM trees in memory.

### Scope Boundaries

* **v0.1 (Current Target):** Read-only parsing for INI, JSON (RFC 8259), and TOML v1.0.0; dot-path typed getters; auto-detection; layered lookups; `line:col` error reporting; conformance and adversarial test suites.
* **v0.2 (Planned / Out of Scope for v0.1):** Writers/serializers, comment-preserving edits, schema codegen macros, and automatic env/CLI flag binding.

---

## Quickstart (Target API)

```goose
// Conceptual v0.1 usage — exact signatures finalized during Phase 1
import goonfig

// Load caller-owned bytes from disk
let raw = read_file("config.toml")

// Auto-detect format from filename hint or content sniffing
let cfg = goonfig.parse(raw, "config.toml")

if cfg.err.code != 0 {
    // Print line:col and message
    report_error(cfg.err)
    return
}

let title  = cfg.get_str("window.title", "App")
let width  = cfg.get_int("window.width", 1280)
let height = cfg.get_int("window.height", 720)
let vsync  = cfg.get_bool("window.vsync", true)
let volume = cfg.get_float("audio.master_volume", 0.8)
```

---

## Architecture

Because Goose packs values inline on data stacks with no heap allocator and constrains recursive growth, `goonfig` avoids recursive-descent AST construction:

1. **Byte-Span Offsets (No Eager String Copying):** Keys and raw string values are recorded as `(start: i32, len: i32)` offsets into the caller-owned input byte buffer. Escape decoding only happens into a caller-provided scratch buffer when requested.
2. **Flat Iterative State Machine:** Each format frontend uses an explicit, bounded container-stack array (tracking current table/object/array depth) instead of recursive function calls. Max-nesting limits are enforced cleanly.
3. **Unified Event/Cursor Core (`core.goose`):**
   * `Format`: `Auto`, `Ini`, `Json`, `Toml`
   * `EventKind`: `SectionStart`, `SectionEnd`, `ArrayStart`, `ArrayEnd`, `Key`, `String`, `Int`, `Float`, `Bool`, `Null`
   * `Span`: `start: i32`, `len: i32`
   * `Error`: `code`, `line`, `col`, `offset`, `msg`
4. **Thin Format Frontends:** `ini.goose`, `json.goose`, and `toml.goose` all emit the same core events so `goonfig.goose` stays small and format-agnostic.

### Repository Layout

```text
goonfig/
├── src/
│   ├── core.goose       # Shared event stream, Span offsets, Error(line, col), path matching, UTF-8 helpers
│   ├── ini.goose        # INI frontend -> emits core events
│   ├── json.goose       # RFC 8259 JSON frontend -> emits core events
│   ├── toml.goose       # TOML v1.0.0 frontend -> emits core events
│   └── goonfig.goose    # Public API: format detect, parse, dot-path getters, layered lookup
├── tests/
│   ├── fixtures/
│   │   ├── valid/       # Equivalent configs in .ini, .json, and .toml
│   │   └── invalid/     # Malformed syntax, bad escapes, deep nesting, truncated input
│   ├── test_ini.goose
│   ├── test_json.goose
│   ├── test_toml.goose
│   └── test_unified.goose
├── examples/
│   └── load_config.goose
└── README.md
```

---

## Format Support Matrix

| Feature | INI | JSON (RFC 8259) | TOML (v1.0.0) |
| :--- | :--- | :--- | :--- |
| Comments | `#` and `;` | Not allowed | `#` |
| Sections / Tables | `[section]` | Nested `{ ... }` | `[table]`, `[[array_of_tables]]`, inline `{ ... }` |
| Dotted Keys | Supported as flat or split | Nested object lookup | Bare, quoted, and dotted keys |
| Strings | Bare, `'...'`, `"..."` | `"..."` with `\uXXXX` & surrogates | Basic, literal, multiline `"""` & `'''` |
| Numbers | Int & Float | RFC 8259 Int & Float (`-0`, exp) | Dec/hex/oct/bin, `_`, `inf`, `nan` |
| Booleans | `true`/`false` | `true`/`false` | `true`/`false` |
| Arrays | N/A in v0.1 | `[ ... ]` (no trailing comma) | `[ ... ]` (trailing comma allowed) |
| Dates / Times | Raw string span | Raw string span | Raw string span in v0.1 |

---

## Phased Build Plan

Execute one phase at a time against a local checkout of `aardappel/goose`, compiling and running tests via `goose` after each phase.

### Phase 0 — Grounding & Scaffold
* Read `docs/tutorial.md` and `docs/index.html` from the local `aardappel/goose` checkout.
* Create the `src/`, `tests/fixtures/{valid,invalid}/`, and `examples/` layout.
* Confirm a minimal test file compiles and executes cleanly with `goose`.

### Phase 1 — Core & INI Frontend
* Implement `src/core.goose`:
  * `Span`, `Format`, `EventKind`, `Error` types.
  * Line/column tracker handling LF, CR, and CRLF.
  * UTF-8 validation and dot-path matching helpers.
* Implement `src/ini.goose`:
  * `[sections]`, `#`/`;` comments, `key = value` and `key: value`, quoted values, basic escapes.
* Write and pass `tests/test_ini.goose` (including malformed lines, unclosed `[`, and invalid escapes).

### Phase 2 — JSON Frontend (RFC 8259)
* Implement `src/json.goose` iteratively (no recursion).
* Cover:
  * All 6 structural characters (`{ } [ ] : ,`).
  * Literals (`true`, `false`, `null`).
  * Numbers (reject leading zeros, handle exponents and `-0`).
  * String escapes (`\"`, `\\`, `\/`, `\b`, `\f`, `\n`, `\r`, `\t`, `\uXXXX` + surrogate pairs).
  * Reject trailing garbage and unescaped control characters.
* Write and pass `tests/test_json.goose` against valid and invalid fixtures.

### Phase 3 — TOML v1.0.0 Frontend
* Implement `src/toml.goose` iteratively.
* Cover:
  * Bare, quoted, and dotted keys.
  * Basic/literal strings (single-line and `"""`/`'''` multiline).
  * Integers (decimal, hex, octal, binary, underscores) and floats (`inf`, `nan`, lowercase).
  * Booleans, arrays (with trailing commas), inline tables (no trailing commas).
  * `[table]` headers and `[[array_of_tables]]`.
  * Store datetimes as raw string spans in v0.1.
* Write and pass `tests/test_toml.goose`.

### Phase 4 — Unified API, Equivalence & Edge-Case Audit
* Implement `src/goonfig.goose`:
  * `detect_format(path_hint, bytes)` (extension first, then content sniffing).
  * Typed getters (`get_str`, `get_int`, `get_float`, `get_bool`, `has_key`).
  * Layered lookup helper (override buffer over base buffer).
* Write and pass `tests/test_unified.goose`: verify identical getter outputs across equivalent `.ini`, `.json`, and `.toml` fixtures.
* Run an adversarial edge-case audit: empty input, 100+ level nesting, truncated strings, invalid UTF-8, mixed line endings, and missing final newlines.

---

## Documentation & Useful Resources

### Goose Language
* [Goose Documentation Index](https://aardappel.github.io/goose/docs/index.html) — Recommended reading order: tutorial, language reference, specification, and design notes.
* [Goose Tutorial (`docs/tutorial.md`)](https://github.com/aardappel/goose/blob/master/docs/tutorial.md) — Data-stack memory model, inline arrays/strings, `goose build`, and TinyCC execution.
* [Goose GitHub Repository](https://github.com/aardappel/goose) — Compiler source, samples, and releases.

### Format Specifications
* [JSON — RFC 8259 (IETF STD 90)](https://www.ietf.org/ietf-ftp/rfc/std/std90.txt) — Canonical grammar for values, objects, arrays, numbers, and strings.
* [TOML Specification v1.0.0](https://toml.io/en/v1.0.0) — Canonical rules for keys, string types, numeric formats, arrays, tables, and inline tables.

---

## OpenCode Starter Prompt

Copy and paste this into OpenCode inside a workspace that has both `goonfig` and a local `aardappel/goose` checkout:

```text
Read `docs/tutorial.md` and `docs/index.html` in the local `aardappel/goose` checkout first to follow current Goose syntax, data-stack memory rules, and build commands.

Build `goonfig` as specified in `README.md`: a pure-Goose, zero-heap-allocation, read-only unified config parser supporting INI, JSON (RFC 8259), and TOML v1.0.0.

Layout: `src/core.goose`, `src/ini.goose`, `src/json.goose`, `src/toml.goose`, `src/goonfig.goose`, and `tests/`.

Constraints:
- Use byte-span offsets into the caller-owned input buffer instead of copying strings.
- Use an iterative container stack instead of recursive descent.
- Report exact `line:col` errors on malformed input.
- Never panic on truncated, invalid UTF-8, or deeply nested input.

Start with Phase 1 (`src/core.goose`, `src/ini.goose`, and `tests/test_ini.goose`). Compile and run the tests using `goose`, fix all errors, and stop when Phase 1 passes cleanly so we can move to Phase 2 (JSON).
```