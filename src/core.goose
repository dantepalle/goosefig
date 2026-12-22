// goosefig core: shared event model, byte spans, errors, position reporting,
// UTF-8 validation and dot-path helpers. No heap; every value stays inline.

import std;

// --- Error codes ----------------------------------------------------------

let ERR_NONE = 0;
let ERR_INVALID_UTF8 = 1;
let ERR_SYNTAX = 2;
let ERR_UNTERMINATED_STRING = 3;
let ERR_BAD_ESCAPE = 4;
let ERR_UNCLOSED_SECTION = 5;
let ERR_MISSING_SEPARATOR = 6;
let ERR_EMPTY_KEY = 7;
let ERR_EMPTY_SECTION = 8;
let ERR_NESTING = 9;
let ERR_TRAILING = 10;

// Maximum container depth for the iterative frontends (JSON, TOML).
let MAX_NESTING = 64;

// --- Shared types ---------------------------------------------------------

enum Format { Auto, Ini, Json, Toml }

enum EventKind {
    SectionStart,
    SectionEnd,
    ArrayStart,
    ArrayEnd,
    Key,
    String,
    Int,
    Float,
    Bool,
    Null,
}

// A byte range inside the caller-owned input buffer.
struct Span { start: i32, len: i32 }

// One event of the flat stream. For a quoted string, `span` covers the raw
// bytes between the quotes; `escaped` says that those bytes need escape
// decoding into a scratch buffer when the value is read. `multiline` marks
// a TOML multiline string (the first newline is already trimmed from span).
struct Event {
    kind: EventKind,
    span: Span,
    quoted: bool = false,
    escaped: bool = false,
    multiline: bool = false,
}

// An error with its exact position in the input. `msg` is a small inline
// string, so Error stays a fixed-size, copyable value.
struct Error {
    code: i32 = 0,
    line: i32 = 0,
    col: i32 = 0,
    offset: i32 = 0,
    msg: u8[..96] = "",
}

// A 1-based line and column.
struct LineCol { line: i32, col: i32 }

// The result of a parse: the format used, the caller-owned input bytes, an
// error (code 0 means success) and the flat event list.
struct Config {
    format: Format,
    src: const u8[:],
    err: Error,
    events: Event[>..],
}

// --- Text form ------------------------------------------------------------

fn kind_name(k: EventKind) -> const u8[:] {
    match k {
        SectionStart => "SectionStart",
        SectionEnd => "SectionEnd",
        ArrayStart => "ArrayStart",
        ArrayEnd => "ArrayEnd",
        Key => "Key",
        String => "String",
        Int => "Int",
        Float => "Float",
        Bool => "Bool",
        Null => "Null",
    }
}

fn format(out: u8[>..]&, k: EventKind) { format(out, kind_name(k)); }

fn format(out: u8[>..]&, sp: Span) { format(out, sp.start, "+", sp.len); }

fn format(out: u8[>..]&, e: Error) {
    format(out, e.line, ":", e.col, ": ", e.msg, " (code ", e.code, ")");
}

// --- Positions ------------------------------------------------------------

// Length of a UTF-8 byte order mark at the start of `src`, or 0.
fn bom_len(src: const u8[:]) -> i64 {
    if src.len >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF { return 3; }
    return 0;
}

// 1-based line and column of `offset`, counting bytes after the start of the
// line. LF, CR and CRLF all end a line. A leading UTF-8 BOM is not counted.
fn line_col_at(src: const u8[:], offset: i64) -> LineCol {
    var line: i64 = 1;
    var col: i64 = 1;
    let n = if offset < src.len { offset } else { src.len };
    var i: i64 = 0;
    if n >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF { i = 3; }
    while i < n {
        let c = src[i];
        if c == '\r' {
            line++;
            col = 1;
            if i + 1 < n && src[i + 1] == '\n' { i++; }
        } else if c == '\n' {
            line++;
            col = 1;
        } else {
            col++;
        }
        i++;
    }
    return LineCol { line: line as i32, col: col as i32 };
}

fn make_error(src: const u8[:], code: i32, offset: i64, msg: const u8[:]) -> Error {
    let lc = line_col_at(src, offset);
    var e = Error { code: code, line: lc.line, col: lc.col, offset: offset as i32 };
    format(e.msg, msg);
    return e;
}

// --- UTF-8 ----------------------------------------------------------------

// Offset of the first byte that starts an invalid UTF-8 sequence, or -1 when
// the whole input is valid. Rejects overlong forms, surrogates, values above
// U+10FFFF and truncated sequences.
fn utf8_error_at(src: const u8[:]) -> i64 {
    var i: i64 = 0;
    let n = src.len;
    while i < n {
        let b0 = src[i];
        if b0 < 0x80 { i++; continue; }
        var need: i64 = 0;
        var lo: u8 = 0x80;
        var hi: u8 = 0xBF;
        if b0 >= 0xC2 && b0 <= 0xDF {
            need = 2;
        } else if b0 == 0xE0 {
            need = 3;
            lo = 0xA0;
        } else if b0 >= 0xE1 && b0 <= 0xEC {
            need = 3;
        } else if b0 == 0xED {
            need = 3;
            hi = 0x9F;
        } else if b0 >= 0xEE && b0 <= 0xEF {
            need = 3;
        } else if b0 == 0xF0 {
            need = 4;
            lo = 0x90;
        } else if b0 >= 0xF1 && b0 <= 0xF3 {
            need = 4;
        } else if b0 == 0xF4 {
            need = 4;
            hi = 0x8F;
        } else {
            return i;
        }
        if i + need > n { return i; }
        let b1 = src[i + 1];
        if b1 < lo || b1 > hi { return i; }
        if need >= 3 {
            let b2 = src[i + 2];
            if b2 < 0x80 || b2 > 0xBF { return i; }
        }
        if need == 4 {
            let b3 = src[i + 3];
            if b3 < 0x80 || b3 > 0xBF { return i; }
        }
        i += need;
    }
    return -1;
}

fn utf8_valid(src: const u8[:]) -> bool { return utf8_error_at(src) < 0; }

// --- Spans and escapes ----------------------------------------------------

// The bytes a span points at, clamped to `src` so a bad span never panics.
fn span_bytes(src: const u8[:], sp: Span) -> const u8[:] {
    var s = sp.start as i64;
    var l = sp.len as i64;
    if s < 0 { s = 0; }
    if l < 0 { l = 0; }
    if s >= src.len { return src[src.len..]; }
    if s + l > src.len { l = src.len - s; }
    return src[s..s + l];
}

// Reads `n` hexadecimal digits at `at`, or returns false.
fn hex_digits(s: const u8[:], at: i64, n: i64) -> i64, bool {
    if at < 0 || at + n > s.len { return 0, false; }
    var v: i64 = 0;
    for i in n {
        let d = ascii::hex_value(s[at + i]);
        if d < 0 { return 0, false; }
        v = v * 16 + d;
    }
    return v, true;
}

// Length in bytes of the valid escape at `at` (s[at] == '\\'), limited to
// `end`, or -1 when it is not valid. Same set as decode_escapes; a \u high
// surrogate counts as one escape together with its \u low surrogate. Used to
// validate a string in one pass without a scratch buffer.
fn escape_len(s: const u8[:], at: i64, end: i64) -> i64 {
    if at + 1 >= end { return -1; }
    let sub = s[at..end];
    let e = sub[1];
    if e == '\\' || e == '"' || e == '\'' || e == '/' || e == 'n' || e == 't' ||
        e == 'r' || e == '0' || e == 'b' || e == 'f' { return 2; }
    if e == 'x' {
        let v, ok = hex_digits(sub, 2, 2);
        if !ok { return -1; }
        return 4;
    }
    if e == 'u' {
        let v, ok = hex_digits(sub, 2, 4);
        if !ok { return -1; }
        if v >= 0xD800 && v <= 0xDBFF {
            if sub.len < 12 || sub[6] != '\\' || sub[7] != 'u' { return -1; }
            let lo, lok = hex_digits(sub, 8, 4);
            if !lok || lo < 0xDC00 || lo > 0xDFFF { return -1; }
            return 12;
        }
        if v >= 0xDC00 && v <= 0xDFFF { return -1; }
        return 6;
    }
    if e == 'U' {
        let v, ok = hex_digits(sub, 2, 8);
        if !ok || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) { return -1; }
        return 10;
    }
    return -1;
}

// Decodes the escape sequences of a quoted string into `out`. Returns -1 on
// success, or the byte index in `raw` where a bad escape starts. Supported:
// \\ \" \' \/ \n \t \r \0 \b \f \xNN \uXXXX \UXXXXXXXX. A \u escape
// may be a surrogate pair (high followed by \u low); a lone surrogate is bad.
fn decode_escapes(raw: const u8[:], out: u8[>..]&) -> i64 {
    var i: i64 = 0;
    while i < raw.len {
        let c = raw[i];
        if c != '\\' { out.push(c); i++; continue; }
        let start = i;
        i++;
        if i >= raw.len { return start; }
        let e = raw[i];
        i++;
        if e == '\\' {
            out.push('\\');
        } else if e == '"' {
            out.push('"');
        } else if e == '\'' {
            out.push('\'');
        } else if e == '/' {
            out.push('/');
        } else if e == 'n' {
            out.push('\n');
        } else if e == 't' {
            out.push('\t');
        } else if e == 'r' {
            out.push('\r');
        } else if e == '0' {
            out.push(0);
        } else if e == 'b' {
            out.push(8);
        } else if e == 'f' {
            out.push(12);
        } else if e == 'x' {
            let v, ok = hex_digits(raw, i, 2);
            if !ok { return start; }
            out.push(v as u8);
            i += 2;
        } else if e == 'u' {
            let v, ok = hex_digits(raw, i, 4);
            if !ok { return start; }
            i += 4;
            if v >= 0xD800 && v <= 0xDBFF {
                // High surrogate: must be followed by \uXXXX low surrogate.
                if i + 6 > raw.len || raw[i] != '\\' || raw[i + 1] != 'u' { return start; }
                let lo, lok = hex_digits(raw, i + 2, 4);
                if !lok || lo < 0xDC00 || lo > 0xDFFF { return start; }
                i += 6;
                push_utf8(out, 0x10000 + (v - 0xD800) * 1024 + (lo - 0xDC00));
            } else if v >= 0xDC00 && v <= 0xDFFF {
                return start;
            } else {
                push_utf8(out, v);
            }
        } else if e == 'U' {
            let v, ok = hex_digits(raw, i, 8);
            if !ok || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) { return start; }
            push_utf8(out, v);
            i += 8;
        } else {
            return start;
        }
    }
    return -1;
}

// --- Dot paths ------------------------------------------------------------

// The first path segment, as a span into `path`.
fn path_head(path: const u8[:]) -> Span {
    var i: i64 = 0;
    while i < path.len && path[i] != '.' { i++; }
    return Span { start: 0, len: i as i32 };
}

// Everything after the first segment and its dot (empty for a one-segment path).
fn path_tail(path: const u8[:]) -> const u8[:] {
    var i: i64 = 0;
    while i < path.len && path[i] != '.' { i++; }
    if i >= path.len { return path[0..0]; }
    return path[i + 1..];
}

// True when `path` is `key` (for an empty `prefix`) or `prefix + "." + key`.
fn dot_path_match(prefix: const u8[:], key: const u8[:], path: const u8[:]) -> bool {
    if prefix.len == 0 { return path == key; }
    if path.len < prefix.len + 1 { return false; }
    if path[..prefix.len] != prefix { return false; }
    if path[prefix.len] != '.' { return false; }
    return path[prefix.len + 1..] == key;
}
