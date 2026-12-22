# goosefig

**Zero-heap, single-dependency unified config parser (INI, JSON, TOML) for [Goose](https://github.com/aardappel/goose).**

`goosefig` reads `.ini`, `.json`, and `.toml` configuration files through one flat, predictable, heapless API. It uses byte spans into the caller's buffer, an iterative container stack, and reports errors with exact `line:col` positions. It never panics on bad input.

---

## Features

* **Pure Goose, one dependency:** Imports only the standard library.
* **No heap:** Keys and values stay as byte spans into the caller-owned buffer. The container stack is a fixed array. No value is copied during parse.
* **One getter API for all formats:** Auto-detects the format by extension or by content, then reads typed values with dot paths.
* **Exact errors:** Each error has `code`, `line`, `col`, `offset`, and `msg`. A UTF-8 BOM is skipped and not counted in the position.
* **Layered lookup:** Read a value from an override config (for example, a user file) with a base config as fallback. The override is ignored when it failed to parse.
* **Bounded input:** Parsing is iterative. Container depth is capped at `MAX_NESTING` (64). Malformed UTF-8, truncated strings, and deep nesting cause an error, not a crash.

### Scope

* **Current (v0.1):** Read-only parsing for INI, JSON (RFC 8259), and TOML v1.0.0. Typed getters, format detection, layered lookup, `line:col` errors, and test suites.
* **Not included:** Writers, comment-preserving edits, schema codegen, env/CLI binding, array indexing by path, and duplicate key/table checks.

---

## Quickstart

```goose
import std;
import goosefig from "../src";

fn main() {
    var raw: u8[>..] = [];
    if !read_file("config.toml", raw) {
        print("cannot read config.toml");
        return;
    }

    // Detect format from the name extension, then fall back to content sniffing.
    var cfg = parse(raw, "config.toml");
    if cfg.err.code != 0 {
        print("error: ", cfg.err);   // prints "line:col: message (code N)"
        return;
    }

    var scratch: u8[>..] = [];
    get_str(cfg, "window.title", "App", scratch);
    let width  = get_int(cfg, "window.width", 1280);
    let height = get_int(cfg, "window.height", 720);
    let vsync  = get_bool(cfg, "window.vsync", true);
    let volume = get_float(cfg, "audio.master_volume", 0.8);

    print(scratch, width, height, vsync, volume);
}
```

See `examples/load_config.goose` for a full program.

### String getter

`get_str(cfg, path, default, out) -> bool` writes the value into `out`, which is caller-owned scratch. It returns `true` when the key holds a string and `false` when the default was used. Copy `out` if you need to keep it across another `get_str` call.

Values are escape-decoded only when read and only when the string has escapes. `get_int`, `get_float`, `get_bool`, and `has_key` use no allocation.

---

## API

All public functions are in the `goosefig` package (`src/goosefig.goose`).

| Function | Purpose |
| :--- | :--- |
| `parse(src, path_hint) -> Config` | Detect the format, then parse `src`. Check `cfg.err.code == 0`. |
| `parse_as(src, fmt) -> Config` | Parse with an explicit `Format` (`Ini`, `Json`, `Toml`). |
| `detect_format(path_hint, bytes) -> Format` | Pick the format from the extension (`.ini`, `.json`, `.toml`, any case), then from the content. |
| `get_str(cfg, path, def, out) -> bool` | Read a string into `out`. |
| `get_int(cfg, path, def) -> i64` | Read an integer. |
| `get_float(cfg, path, def) -> f64` | Read a float. |
| `get_bool(cfg, path, def) -> bool` | Read a boolean. |
| `has_key(cfg, path) -> bool` | True when any event (key, section, array, or value) has this path. |
| `layer_has_key(base, over, path) -> bool` | `has_key` with override first. |
| `layer_get_str/int/float/bool(base, over, path, def[, out])` | Read from `over` when it parsed and has the value; else from `base`. |

### Dot paths

* A dot joins key segments: `audio.master_volume`.
* Quoted keys keep dots as part of one key. In TOML, `"a.b" = 1` is read as the single key `a.b`.
* Keys with escape sequences are matched without a scratch buffer. `"a\u0062"` matches the path `ab`, and `"x\u002ey"` matches `x.y`.
* Array elements are not addressable by path. `has_key` does not match inside an array.

### Errors

| Code | Name | Meaning |
| :--- | :--- | :--- |
| 0 | `ERR_NONE` | No error. |
| 1 | `ERR_INVALID_UTF8` | Input bytes are not valid UTF-8. |
| 2 | `ERR_SYNTAX` | Syntax error. |
| 3 | `ERR_UNTERMINATED_STRING` | String has no closing quote. |
| 4 | `ERR_BAD_ESCAPE` | Invalid escape sequence. |
| 5 | `ERR_UNCLOSED_SECTION` | INI or TOML header has no closing `]`. |
| 6 | `ERR_MISSING_SEPARATOR` | Key has no `=` or `:` separator. |
| 7 | `ERR_EMPTY_KEY` | Key is empty. |
| 8 | `ERR_EMPTY_SECTION` | Section or table name is empty. |
| 9 | `ERR_NESTING` | Container depth is over `MAX_NESTING`. |
| 10 | `ERR_TRAILING` | Extra data after the root value. |

---

## Architecture

Goose keeps values inline on data stacks and has no heap allocator. `goosefig` therefore avoids recursive AST trees:

1. **Byte-span offsets:** Keys and raw values are stored as `Span { start, len }` offsets into the caller-owned buffer. No string is copied during parse.
2. **Iterative state machines:** `ini.goose`, `json.goose`, and `toml.goose` each use an explicit bounded container stack, not recursion.
3. **Shared event stream:** All frontends emit the same `Event` list. Object and table values emit `SectionStart`/`SectionEnd`. Arrays emit `ArrayStart`/`ArrayEnd`. Values emit `Key` then one of `String`, `Int`, `Float`, `Bool`, or `Null`. A TOML dotted key opens one `SectionStart` per leading segment and closes it after the value. `[[array_of_tables]]` reopens the chain.
4. **Thin core (`core.goose`):** Shared types (`Format`, `EventKind`, `Span`, `Error`, `Config`), error codes, BOM handling, `line_col_at`, UTF-8 validation, and one-pass escape checking/decoding.

### Repository Layout

```text
goosefig/
├── src/
│   ├── core.goose       # Shared events, spans, errors, UTF-8 and escape helpers
│   ├── ini.goose        # INI frontend
│   ├── json.goose       # RFC 8259 JSON frontend
│   ├── toml.goose       # TOML v1.0.0 frontend
│   └── goosefig.goose    # Public API: detect, parse, getters, layers
├── tests/
│   ├── fixtures/
│   │   ├── valid/       # basic.ini, basic.json, basic.toml (same values)
│   │   └── invalid/     # Bad syntax, escapes, nesting, and truncated input
│   ├── test_ini.goose
│   ├── test_json.goose
│   ├── test_toml.goose
│   ├── test_unified.goose
│   └── bench.goose      # Parsing and getter timings
├── examples/
│   └── load_config.goose
└── README.md
```

---

## Format Support

| Feature | INI | JSON (RFC 8259) | TOML (v1.0.0) |
| :--- | :--- | :--- | :--- |
| Comments | `#` and `;` | Not allowed | `#` |
| Sections / Tables | `[section]` | Nested `{ ... }` | `[table]`, `[[array_of_tables]]`, inline `{ ... }` |
| Dotted Keys | Flat key text | Nested object lookup | Bare, quoted, and dotted keys |
| Strings | Bare, `'...'`, `"..."` with escapes | `"..."` with `\uXXXX` and surrogate pairs | Basic, literal, multiline `"""` and `'''` |
| Numbers | Int and float | Int and float (`-0`, exponent) | Dec/hex/oct/bin, `_`, `inf`, `nan` |
| Booleans | `true`/`false` | `true`/`false` | `true`/`false` |
| Arrays | Not supported | `[ ... ]`, no trailing comma | `[ ... ]`, trailing comma allowed |
| Dates / Times | Raw string span | Raw string span | Raw string span |
| UTF-8 BOM | Skipped | Skipped | Skipped |

Content sniffing rules: `{` is JSON. `[` is TOML when the line is a table header with a bare name and ends with `]`, unless a `:` key separator exists, in which case it is INI. Other `[` is JSON. A first line with `=` or `:` is INI. Empty input is INI. If the extension is unknown and the content is unclear, the result is JSON.

---

## Build, Test, and Benchmark

Run from the repository root with the Goose compiler (`goose`):

```sh
goose check src/goosefig.goose
goose tests/test_ini.goose
goose tests/test_json.goose
goose tests/test_toml.goose
goose tests/test_unified.goose
goose examples/load_config.goose
goose tests/bench.goose
```

Tests read fixtures relative to the repository root. `bench.goose` builds 40-section, 50-key INI/JSON/TOML configs in memory and times parse and `get_int` with `clock_ns()`.

---

## Known Limits

* No duplicate TOML key or table detection.
* No array indexing in paths (`list.0`, `list[0]`) and no array length getter.
* No section key listing yet.
* CRLF inside TOML multiline strings is kept as is.
* `get_int` does not check for overflow.
* Error objects do not include the source line text.
* A TOML file whose first line is a quoted-only table header (`["a"]`) is sniffed as JSON when the extension is unknown. Give the file a `.toml` extension.

---

## References

* [Goose Documentation](https://aardappel.github.io/goose/docs/index.html)
* [Goose Tutorial](https://github.com/aardappel/goose/blob/master/docs/tutorial.md)
* [Goose Repository](https://github.com/aardappel/goose)
* [JSON — RFC 8259](https://www.ietf.org/ietf-ftp/rfc/std/std90.txt)
* [TOML v1.0.0](https://toml.io/en/v1.0.0)
