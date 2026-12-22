// TOML v1.0.0 frontend: emits the shared core event stream.
//
// The parser is iterative. A stack of frames (document, inline table, array,
// dotted-key prefix) drives it, so nesting depth is bounded by MAX_NESTING
// and never touches the call stack.
//
// Event mapping:
//   [window]            -> SectionStart("window") ... SectionEnd at the next
//   title = "App"          header or at end of input
//   a.b = 1             -> SectionStart("a"), Key("b"), Int("1"), SectionEnd
//   a = [1, 2]          -> Key("a"), ArrayStart, Int("1"), Int("2"), ArrayEnd
//   a = { b = 1 }       -> SectionStart("a"), Key("b"), Int("1"), SectionEnd
//   a = [{ b = 1 }]     -> Key("a"), ArrayStart, SectionStart(""), Key("b"),
//                          Int("1"), SectionEnd, ArrayEnd
// Dotted keys open one SectionStart per leading segment and close it right
// after the value. Strings keep their raw bytes; datetimes are raw String
// spans. Array-of-tables headers repeat the same section chain per entry.

import std;
import .core;

struct TomlKeySeg {
    start: i32,
    len: i32,
    quoted: bool,
    escaped: bool,
}

// --- Value helpers (no parser state) --------------------------------------

fn is_dec_digit(c: u8) -> bool { return c >= '0' && c <= '9'; }

fn digit_in_base(c: u8, base: i32) -> bool {
    if base == 16 {
        return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
    }
    if base == 8 { return c >= '0' && c <= '7'; }
    if base == 2 { return c == '0' || c == '1'; }
    return c >= '0' && c <= '9';
}

// One or more digits, with each '_' between two digits.
fn digits_ok(t: const u8[:], from: i64, to: i64, base: i32) -> bool {
    if to <= from { return false; }
    var k = from;
    while k < to {
        let c = t[k];
        if c == '_' {
            if k == from || k + 1 >= to { return false; }
            if !digit_in_base(t[k - 1], base) || !digit_in_base(t[k + 1], base) { return false; }
        } else if !digit_in_base(c, base) {
            return false;
        }
        k++;
    }
    return true;
}

// Classifies a bare token as a TOML number.
// Returns 0 = not a number, 1 = valid int, 2 = valid float, 3 = bad number.
fn classify_number(t: const u8[:]) -> i32 {
    if t.len == 0 { return 0; }
    if t == "inf" || t == "+inf" || t == "-inf" || t == "nan" || t == "+nan" || t == "-nan" { return 2; }
    var p: i64 = 0;
    var signed = false;
    if t[0] == '+' || t[0] == '-' { p = 1; signed = true; }
    if p >= t.len { return 3; }
    if t[p] == '0' && p + 1 < t.len {
        let x = t[p + 1];
        if x == 'x' || x == 'o' || x == 'b' {
            if signed { return 3; }
            var base: i32 = 16;
            if x == 'o' { base = 8; }
            else if x == 'b' { base = 2; }
            if digits_ok(t, p + 2, t.len, base) { return 1; }
            return 3;
        }
    }
    var k = p;
    while k < t.len && (is_dec_digit(t[k]) || t[k] == '_') { k++; }
    if k == p { return 0; }
    if !digits_ok(t, p, k, 10) { return 3; }
    if t[p] == '0' && k > p + 1 { return 3; }
    var is_float = false;
    if k < t.len && t[k] == '.' {
        is_float = true;
        k++;
        let fs = k;
        while k < t.len && (is_dec_digit(t[k]) || t[k] == '_') { k++; }
        if !digits_ok(t, fs, k, 10) { return 3; }
    }
    if k < t.len && (t[k] == 'e' || t[k] == 'E') {
        is_float = true;
        k++;
        if k < t.len && (t[k] == '+' || t[k] == '-') { k++; }
        let es = k;
        while k < t.len && (is_dec_digit(t[k]) || t[k] == '_') { k++; }
        if !digits_ok(t, es, k, 10) { return 3; }
    }
    if k != t.len { return 3; }
    if is_float { return 2; }
    return 1;
}

// --- Datetime helpers -----------------------------------------------------

fn fixed_digits(t: const u8[:], k: i64, count: i64) -> i64 {
    if k < 0 || k + count > t.len { return -1; }
    var v: i64 = 0;
    for d in count {
        let c = t[k + d];
        if c < '0' || c > '9' { return -1; }
        v = v * 10 + (c - '0');
    }
    return v;
}

// End offset of a YYYY-MM-DD date at `k`, or -1 when it is not a valid date.
fn date_at(t: const u8[:], k: i64) -> i64 {
    if k + 10 > t.len { return -1; }
    if t[k + 4] != '-' || t[k + 7] != '-' { return -1; }
    let y = fixed_digits(t, k, 4);
    let m = fixed_digits(t, k + 5, 2);
    let d = fixed_digits(t, k + 8, 2);
    if y < 0 || m < 1 || m > 12 { return -1; }
    var days: i64 = 31;
    if m == 4 || m == 6 || m == 9 || m == 11 {
        days = 30;
    } else if m == 2 {
        days = 28;
        if (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 { days = 29; }
    }
    if d < 1 || d > days { return -1; }
    return k + 10;
}

// End offset of a HH:MM:SS[.frac] time at `k`, or -1.
fn time_at(t: const u8[:], k: i64) -> i64 {
    if k + 8 > t.len { return -1; }
    if t[k + 2] != ':' || t[k + 5] != ':' { return -1; }
    let h = fixed_digits(t, k, 2);
    let mi = fixed_digits(t, k + 3, 2);
    let se = fixed_digits(t, k + 6, 2);
    if h < 0 || h > 23 || mi < 0 || mi > 59 || se < 0 || se > 60 { return -1; }
    var e = k + 8;
    if e < t.len && t[e] == '.' {
        e++;
        let fs = e;
        while e < t.len && is_dec_digit(t[e]) { e++; }
        if e == fs { return -1; }
    }
    return e;
}

// End offset of a Z or +HH:MM offset at `k`, or -1.
fn offset_at(t: const u8[:], k: i64) -> i64 {
    if k < t.len && (t[k] == 'Z' || t[k] == 'z') { return k + 1; }
    if k + 6 <= t.len && (t[k] == '+' || t[k] == '-') && t[k + 3] == ':' {
        let h = fixed_digits(t, k + 1, 2);
        let m = fixed_digits(t, k + 4, 2);
        if h < 0 || h > 23 || m < 0 || m > 59 { return -1; }
        return k + 6;
    }
    return -1;
}

// True for a local time, local date, local date-time or offset date-time.
fn datetime_ok(t: const u8[:]) -> bool {
    if t.len == 0 { return false; }
    if t.len >= 8 && t[2] == ':' {
        return time_at(t, 0) == t.len;
    }
    let de = date_at(t, 0);
    if de < 0 { return false; }
    if de == t.len { return true; }
    let sep = t[de];
    if sep != 'T' && sep != 't' && sep != ' ' { return false; }
    let te = time_at(t, de + 1);
    if te < 0 { return false; }
    if te == t.len { return true; }
    return offset_at(t, te) == t.len;
}

// True for exactly ten bytes that form a valid date.
fn looks_like_date(t: const u8[:]) -> bool {
    return t.len == 10 && date_at(t, 0) == 10;
}

// --- String helpers -------------------------------------------------------

// Decodes a TOML basic string body into `out`. The escapes are assumed valid.
// In multiline mode a line-ending backslash trims itself and all following
// whitespace and newlines. Returns -1 on success, or the byte index of a bad
// escape.
fn decode_toml_string(raw: const u8[:], multiline: bool, out: u8[>..]&) -> i64 {
    var i: i64 = 0;
    while i < raw.len {
        let c = raw[i];
        if c != '\\' { out.push(c); i++; continue; }
        let start = i;
        if i + 1 >= raw.len { return start; }
        let e = raw[i + 1];
        if multiline && (e == ' ' || e == '\t' || e == '\n' || e == '\r') {
            var k = i + 1;
            while k < raw.len && (raw[k] == ' ' || raw[k] == '\t') { k++; }
            let nl = k < raw.len && (raw[k] == '\n' || (raw[k] == '\r' && k + 1 < raw.len && raw[k + 1] == '\n'));
            if !nl { return start; }
            while k < raw.len && (raw[k] == ' ' || raw[k] == '\t' || raw[k] == '\n' || raw[k] == '\r') { k++; }
            i = k;
            continue;
        }
        i += 2;
        if e == 'b' { out.push(8); }
        else if e == 't' { out.push('\t'); }
        else if e == 'n' { out.push('\n'); }
        else if e == 'f' { out.push(12); }
        else if e == 'r' { out.push('\r'); }
        else if e == '"' { out.push('"'); }
        else if e == '\\' { out.push('\\'); }
        else if e == 'u' {
            let v, ok = hex_digits(raw, i, 4);
            if !ok { return start; }
            push_utf8(out, v);
            i += 4;
        } else if e == 'U' {
            let v, ok = hex_digits(raw, i, 8);
            if !ok { return start; }
            push_utf8(out, v);
            i += 8;
        } else {
            return start;
        }
    }
    return -1;
}

// --- Parser ---------------------------------------------------------------

fn parse_toml(src: const u8[:]) -> Config {
    var res = Config { format: Format.Toml, src: src, err: Error { .. }, events: [] };
    let bad_utf8 = utf8_error_at(src);
    if bad_utf8 >= 0 {
        res.err = make_error(src, ERR_INVALID_UTF8, bad_utf8, "invalid UTF-8");
        return res;
    }
    let n = src.len;

    // Frame kinds.
    let K_DOC: i32 = 0;
    let K_INLINE: i32 = 1;
    let K_ARRAY: i32 = 2;
    let K_PREFIX: i32 = 3;
    // Document states.
    let S_DOC_START: i32 = 0;
    let S_DOC_EQ: i32 = 1;
    let S_DOC_AFTER: i32 = 2;
    // Inline table states.
    let S_OBJ_FIRST: i32 = 10;
    let S_OBJ_KEY: i32 = 11;
    let S_OBJ_EQ: i32 = 12;
    let S_OBJ_AFTER: i32 = 13;
    // Array states.
    let S_ARR_ITEM: i32 = 20;
    let S_ARR_AFTER: i32 = 21;

    var st_kind: i32[>..] = [];
    var st_state: i32[>..] = [];
    var pending: TomlKeySeg[>..] = [];
    var header_depth: i64 = 0;
    var i: i64 = 0;
    var ml_start: i64 = 0;
    var saw_bs = false;

    fn emit(kind: EventKind, start: i64, len: i64, quoted: bool, escaped: bool, multiline: bool) {
        res.events.push(Event {
            kind: kind,
            span: Span { start: start as i32, len: len as i32 },
            quoted: quoted,
            escaped: escaped,
            multiline: multiline,
        });
    }

    fn fail(code: i32, at: i64, msg: const u8[:]) {
        res.err = make_error(src, code, at, msg);
    }

    fn skip_ws(from: i64) -> i64 {
        var k = from;
        while k < n && (src[k] == ' ' || src[k] == '\t') { k++; }
        return k;
    }

    // Skips blanks, newlines (LF, CRLF) and comments. Used at top level and
    // inside arrays; a lone CR stops the scan so the token check reports it.
    fn skip_ws_nl(from: i64) -> i64 {
        var k = from;
        while k < n {
            let c = src[k];
            if c == ' ' || c == '\t' || c == '\n' { k++; continue; }
            if c == '\r' && k + 1 < n && src[k + 1] == '\n' { k += 2; continue; }
            if c == '#' {
                while k < n && src[k] != '\n' && src[k] != '\r' { k++; }
                continue;
            }
            break;
        }
        return k;
    }

    fn bare_key_char(c: u8) -> bool {
        return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
            (c >= '0' && c <= '9') || c == '_' || c == '-';
    }

    // Single-line basic string at j (src[j] == '"'). Scans and validates
    // escapes in one pass. Returns the closing quote offset, or -1 after
    // setting an error. Sets `saw_bs`.
    fn scan_basic(j: i64) -> i64 {
        saw_bs = false;
        var k = j + 1;
        while k < n {
            let c = src[k];
            if c == '"' { return k; }
            if c == '\n' || c == '\r' {
                fail(ERR_UNTERMINATED_STRING, j, "unterminated string");
                return -1;
            }
            if c == '\\' {
                saw_bs = true;
                if k + 1 >= n {
                    fail(ERR_UNTERMINATED_STRING, j, "unterminated string");
                    return -1;
                }
                let e = src[k + 1];
                if e == 'b' || e == 't' || e == 'n' || e == 'f' || e == 'r' || e == '"' || e == '\\' {
                    k += 2;
                    continue;
                }
                if e == 'u' {
                    let v, ok = hex_digits(src, k + 2, 4);
                    if !ok || (v >= 0xD800 && v <= 0xDFFF) {
                        fail(ERR_BAD_ESCAPE, k, "bad escape in string");
                        return -1;
                    }
                    k += 6;
                    continue;
                }
                if e == 'U' {
                    let v, ok = hex_digits(src, k + 2, 8);
                    if !ok || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) {
                        fail(ERR_BAD_ESCAPE, k, "bad escape in string");
                        return -1;
                    }
                    k += 10;
                    continue;
                }
                fail(ERR_BAD_ESCAPE, k, "bad escape in string");
                return -1;
            }
            if (c < 0x20 && c != '\t') || c == 0x7F {
                fail(ERR_SYNTAX, k, "control character in string");
                return -1;
            }
            k++;
        }
        fail(ERR_UNTERMINATED_STRING, j, "unterminated string");
        return -1;
    }

    // Single-line literal string at j (src[j] == '\'').
    fn scan_literal(j: i64) -> i64 {
        var k = j + 1;
        while k < n {
            let c = src[k];
            if c == '\'' { return k; }
            if c == '\n' || c == '\r' {
                fail(ERR_UNTERMINATED_STRING, j, "unterminated string");
                return -1;
            }
            if (c < 0x20 && c != '\t') || c == 0x7F {
                fail(ERR_SYNTAX, k, "control character in string");
                return -1;
            }
            k++;
        }
        fail(ERR_UNTERMINATED_STRING, j, "unterminated string");
        return -1;
    }

    // Multiline basic string at j (src[j..j+3] == "\"\"\""). Returns the
    // offset where the closing triple starts, or -1. Sets `ml_start` (content
    // start, after a trimmed first newline) and `saw_bs`.
    fn scan_ml_basic(j: i64) -> i64 {
        saw_bs = false;
        var k = j + 3;
        ml_start = k;
        if k < n && src[k] == '\n' { k++; ml_start = k; }
        else if k + 1 < n && src[k] == '\r' && src[k + 1] == '\n' { k += 2; ml_start = k; }
        while k < n {
            let c = src[k];
            if c == '"' {
                var r: i64 = 0;
                while k + r < n && src[k + r] == '"' { r++; }
                if r >= 3 {
                    if r > 5 {
                        fail(ERR_SYNTAX, k, "too many quotes in multiline string");
                        return -1;
                    }
                    return k + r - 3;
                }
                k += r;
                continue;
            }
            if c == '\\' {
                saw_bs = true;
                var p = k + 1;
                while p < n && (src[p] == ' ' || src[p] == '\t') { p++; }
                if p < n && (src[p] == '\n' || (src[p] == '\r' && p + 1 < n && src[p + 1] == '\n')) {
                    // Line-ending backslash: trim ws and newlines that follow.
                    if src[p] == '\r' { p += 2; } else { p++; }
                    while p < n && (src[p] == ' ' || src[p] == '\t' || src[p] == '\n' || (src[p] == '\r' && p + 1 < n && src[p + 1] == '\n')) {
                        if src[p] == '\r' { p += 2; } else { p++; }
                    }
                    k = p;
                    continue;
                }
                if k + 1 >= n {
                    fail(ERR_UNTERMINATED_STRING, j, "unterminated multiline string");
                    return -1;
                }
                let e = src[k + 1];
                if e == 'b' || e == 't' || e == 'n' || e == 'f' || e == 'r' || e == '"' || e == '\\' {
                    k += 2;
                    continue;
                }
                if e == 'u' {
                    let v, ok = hex_digits(src, k + 2, 4);
                    if !ok || (v >= 0xD800 && v <= 0xDFFF) {
                        fail(ERR_BAD_ESCAPE, k, "bad escape in string");
                        return -1;
                    }
                    k += 6;
                    continue;
                }
                if e == 'U' {
                    let v, ok = hex_digits(src, k + 2, 8);
                    if !ok || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) {
                        fail(ERR_BAD_ESCAPE, k, "bad escape in string");
                        return -1;
                    }
                    k += 10;
                    continue;
                }
                fail(ERR_BAD_ESCAPE, k, "bad escape in string");
                return -1;
            }
            if c == '\r' {
                if k + 1 < n && src[k + 1] == '\n' { k += 2; continue; }
                fail(ERR_SYNTAX, k, "bare carriage return in string");
                return -1;
            }
            if c == '\n' || c == '\t' { k++; continue; }
            if c < 0x20 || c == 0x7F {
                fail(ERR_SYNTAX, k, "control character in string");
                return -1;
            }
            k++;
        }
        fail(ERR_UNTERMINATED_STRING, j, "unterminated multiline string");
        return -1;
    }

    // Multiline literal string at j (src[j..j+3] == "'''").
    fn scan_ml_literal(j: i64) -> i64 {
        var k = j + 3;
        ml_start = k;
        if k < n && src[k] == '\n' { k++; ml_start = k; }
        else if k + 1 < n && src[k] == '\r' && src[k + 1] == '\n' { k += 2; ml_start = k; }
        while k < n {
            let c = src[k];
            if c == '\'' {
                var r: i64 = 0;
                while k + r < n && src[k + r] == '\'' { r++; }
                if r >= 3 {
                    if r > 5 {
                        fail(ERR_SYNTAX, k, "too many quotes in multiline string");
                        return -1;
                    }
                    return k + r - 3;
                }
                k += r;
                continue;
            }
            if c == '\r' {
                if k + 1 < n && src[k + 1] == '\n' { k += 2; continue; }
                fail(ERR_SYNTAX, k, "bare carriage return in string");
                return -1;
            }
            if c == '\n' || c == '\t' { k++; continue; }
            if c < 0x20 || c == 0x7F {
                fail(ERR_SYNTAX, k, "control character in string");
                return -1;
            }
            k++;
        }
        fail(ERR_UNTERMINATED_STRING, j, "unterminated multiline string");
        return -1;
    }

    // Parses the string value at j (basic, literal, or multiline). Emits the
    // String event. Returns the new offset, or -1 after setting an error.
    fn parse_string_value(j: i64) -> i64 {
        if src[j] == '"' {
            if j + 2 < n && src[j + 1] == '"' && src[j + 2] == '"' {
                let close = scan_ml_basic(j);
                if close < 0 { return -1; }
                emit(EventKind.String, ml_start, close - ml_start, true, saw_bs, true);
                return close + 3;
            }
            let close = scan_basic(j);
            if close < 0 { return -1; }
            emit(EventKind.String, j + 1, close - j - 1, true, saw_bs, false);
            return close + 1;
        }
        if j + 2 < n && src[j + 1] == '\'' && src[j + 2] == '\'' {
            let close = scan_ml_literal(j);
            if close < 0 { return -1; }
            emit(EventKind.String, ml_start, close - ml_start, true, false, true);
            return close + 3;
        }
        let close = scan_literal(j);
        if close < 0 { return -1; }
        emit(EventKind.String, j + 1, close - j - 1, true, false, false);
        return close + 1;
    }

    // Parses a dotted key at `from` into `pending`, skipping blanks around
    // dots and after the key. Returns the offset after the key, or -1.
    fn parse_key(from: i64) -> i64 {
        var k = skip_ws(from);
        var more = true;
        while more {
            if k >= n {
                fail(ERR_SYNTAX, k, "expected key");
                return -1;
            }
            let c = src[k];
            if c == '"' {
                if k + 2 < n && src[k + 1] == '"' && src[k + 2] == '"' {
                    fail(ERR_SYNTAX, k, "multiline string cannot be a key");
                    return -1;
                }
                let close = scan_basic(k);
                if close < 0 { return -1; }
                pending.push(TomlKeySeg { start: (k + 1) as i32, len: (close - k - 1) as i32, quoted: true, escaped: saw_bs });
                k = close + 1;
            } else if c == '\'' {
                if k + 2 < n && src[k + 1] == '\'' && src[k + 2] == '\'' {
                    fail(ERR_SYNTAX, k, "multiline string cannot be a key");
                    return -1;
                }
                let close = scan_literal(k);
                if close < 0 { return -1; }
                pending.push(TomlKeySeg { start: (k + 1) as i32, len: (close - k - 1) as i32, quoted: true, escaped: false });
                k = close + 1;
            } else if bare_key_char(c) {
                let start = k;
                while k < n && bare_key_char(src[k]) { k++; }
                pending.push(TomlKeySeg { start: start as i32, len: (k - start) as i32, quoted: false, escaped: false });
            } else {
                fail(ERR_SYNTAX, k, "expected key");
                return -1;
            }
            k = skip_ws(k);
            if k < n && src[k] == '.' {
                k = skip_ws(k + 1);
                continue;
            }
            more = false;
        }
        return k;
    }

    // Token scan for a bare value: stops at blanks, newlines, ',', ']', '}', '#'.
    fn scan_bare_token(from: i64) -> i64 {
        var k = from;
        while k < n {
            let c = src[k];
            if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == ',' || c == ']' || c == '}' || c == '#' { break; }
            k++;
        }
        return k;
    }

    // Parses a bare value at j: bool, int, float or datetime. Returns the new
    // offset, or -1 after setting an error.
    fn parse_bare_value(j: i64) -> i64 {
        var k = scan_bare_token(j);
        if k == j {
            fail(ERR_SYNTAX, j, "invalid value");
            return -1;
        }
        var tok_end = k;
        // A date and a time may be separated by one space.
        if k < n && src[k] == ' ' && looks_like_date(src[j..k]) && k + 1 < n && is_dec_digit(src[k + 1]) {
            let k2 = scan_bare_token(k + 1);
            if k2 > k + 1 { tok_end = k2; }
        }
        let tok = src[j..tok_end];
        if tok == "true" || tok == "false" {
            emit(EventKind.Bool, j, tok_end - j, false, false, false);
            return tok_end;
        }
        let cls = classify_number(tok);
        if cls == 1 {
            emit(EventKind.Int, j, tok_end - j, false, false, false);
            return tok_end;
        }
        if cls == 2 {
            emit(EventKind.Float, j, tok_end - j, false, false, false);
            return tok_end;
        }
        // Tokens with dates are not numbers, so try datetime after numbers.
        if datetime_ok(tok) {
            emit(EventKind.String, j, tok_end - j, false, false, false);
            return tok_end;
        }
        fail(ERR_SYNTAX, j, "invalid value");
        return -1;
    }

    // Pops any dotted-key prefix frames on top of the stack and closes them.
    fn finish_value() {
        while st_kind.len > 1 && st_kind[st_kind.len - 1] == K_PREFIX {
            st_kind.pop();
            st_state.pop();
            emit(EventKind.SectionEnd, 0, 0, false, false, false);
        }
    }

    // Pops the top container frame and emits its end event(s).
    fn close_frame() {
        let k = st_kind.len - 1;
        let kind = st_kind[k];
        st_kind.pop();
        st_state.pop();
        if kind == K_INLINE {
            emit(EventKind.SectionEnd, 0, 0, false, false, false);
        } else {
            emit(EventKind.ArrayEnd, i, 0, false, false, false);
        }
        finish_value();
    }

    // Parses a [table] or [[array_of_tables]] header at j. Closes the open
    // header chain, opens the new one, and sets `i` after the last bracket.
    fn parse_header(j: i64) -> bool {
        var aot = false;
        var k = j + 1;
        if k < n && src[k] == '[' { aot = true; k++; }
        pending.clear();
        let first = skip_ws(k);
        if first < n && src[first] == ']' {
            fail(ERR_EMPTY_SECTION, j, "empty table header");
            return false;
        }
        k = parse_key(k);
        if k < 0 { return false; }
        if pending.len == 0 {
            fail(ERR_EMPTY_SECTION, j, "empty table header");
            return false;
        }
        if k >= n || src[k] != ']' {
            fail(ERR_UNCLOSED_SECTION, j, "unclosed table header");
            return false;
        }
        k++;
        if aot {
            if k >= n || src[k] != ']' {
                fail(ERR_UNCLOSED_SECTION, j, "unclosed array-of-tables header");
                return false;
            }
            k++;
        }
        var c: i64 = 0;
        while c < header_depth {
            emit(EventKind.SectionEnd, 0, 0, false, false, false);
            c++;
        }
        var q: i64 = 0;
        while q < pending.len {
            let s = pending[q];
            emit(EventKind.SectionStart, s.start, s.len, s.quoted, s.escaped, false);
            q++;
        }
        header_depth = pending.len;
        pending.clear();
        i = k;
        return true;
    }

    // Emits SectionStart for the leading key segments, opens prefix frames for
    // them, and emits Key for the last segment.
    fn emit_key_segments(key_in_value: bool) {
        var q: i64 = 0;
        if key_in_value {
            // Inline table value: every segment becomes a section.
            while q < pending.len {
                let s = pending[q];
                emit(EventKind.SectionStart, s.start, s.len, s.quoted, s.escaped, false);
                if q < pending.len - 1 {
                    st_kind.push(K_PREFIX);
                    st_state.push(0);
                }
                q++;
            }
            return;
        }
        while q < pending.len - 1 {
            let s = pending[q];
            emit(EventKind.SectionStart, s.start, s.len, s.quoted, s.escaped, false);
            st_kind.push(K_PREFIX);
            st_state.push(0);
            q++;
        }
        let last = pending[pending.len - 1];
        emit(EventKind.Key, last.start, last.len, last.quoted, last.escaped, false);
    }

    st_kind.push(K_DOC);
    st_state.push(S_DOC_START);
    i = bom_len(src);
    var expect_value = false;

    while true {
        if expect_value {
            let parent = st_kind[st_kind.len - 1];
            if parent == K_ARRAY { i = skip_ws_nl(i); } else { i = skip_ws(i); }
            if i >= n {
                fail(ERR_SYNTAX, i, "unexpected end of input, expected value");
                return res;
            }
            let c = src[i];
            let is_kv = parent != K_ARRAY;
            if c == '{' {
                if st_kind.len > MAX_NESTING {
                    fail(ERR_NESTING, i, "nesting too deep");
                    return res;
                }
                if is_kv {
                    emit_key_segments(true);
                } else {
                    emit(EventKind.SectionStart, i, 0, false, false, false);
                }
                pending.clear();
                st_kind.push(K_INLINE);
                st_state.push(S_OBJ_FIRST);
                expect_value = false;
                i = skip_ws(i + 1);
                continue;
            }
            if c == '[' {
                if st_kind.len > MAX_NESTING {
                    fail(ERR_NESTING, i, "nesting too deep");
                    return res;
                }
                if is_kv {
                    emit_key_segments(false);
                }
                pending.clear();
                emit(EventKind.ArrayStart, i, 0, false, false, false);
                st_kind.push(K_ARRAY);
                st_state.push(S_ARR_ITEM);
                expect_value = false;
                i = skip_ws_nl(i + 1);
                continue;
            }
            if is_kv {
                emit_key_segments(false);
                pending.clear();
            }
            if c == '"' || c == '\'' {
                i = parse_string_value(i);
            } else {
                i = parse_bare_value(i);
            }
            if i < 0 { return res; }
            expect_value = false;
            finish_value();
            continue;
        }

        let top = st_kind.len - 1;
        let kind = st_kind[top];
        let st = st_state[top];

        if kind == K_PREFIX {
            finish_value();
            continue;
        }

        if kind == K_DOC {
            if st == S_DOC_START {
                i = skip_ws_nl(i);
                if i >= n { break; }
                if src[i] == '[' {
                    if !parse_header(i) { return res; }
                    st_state[top] = S_DOC_AFTER;
                    continue;
                }
                pending.clear();
                let k = parse_key(i);
                if k < 0 { return res; }
                i = k;
                st_state[top] = S_DOC_EQ;
                continue;
            }
            if st == S_DOC_EQ {
                i = skip_ws(i);
                if i >= n || src[i] != '=' {
                    fail(ERR_SYNTAX, i, "expected '='");
                    return res;
                }
                i = skip_ws(i + 1);
                st_state[top] = S_DOC_AFTER;
                expect_value = true;
                continue;
            }
            // S_DOC_AFTER: end of a top-level line.
            i = skip_ws(i);
            if i < n && src[i] == '#' {
                while i < n && src[i] != '\n' && src[i] != '\r' { i++; }
            }
            if i >= n {
                st_state[top] = S_DOC_START;
                continue;
            }
            if src[i] == '\n' {
                i++;
                st_state[top] = S_DOC_START;
                continue;
            }
            if src[i] == '\r' && i + 1 < n && src[i + 1] == '\n' {
                i += 2;
                st_state[top] = S_DOC_START;
                continue;
            }
            fail(ERR_SYNTAX, i, "expected newline after value");
            return res;
        }

        if kind == K_INLINE {
            i = skip_ws(i);
            if st == S_OBJ_FIRST {
                if i < n && src[i] == '}' {
                    close_frame();
                    i++;
                    continue;
                }
                pending.clear();
                let k = parse_key(i);
                if k < 0 { return res; }
                i = k;
                st_state[top] = S_OBJ_EQ;
                continue;
            }
            if st == S_OBJ_KEY {
                if i < n && src[i] == '}' {
                    fail(ERR_SYNTAX, i, "trailing comma in inline table");
                    return res;
                }
                pending.clear();
                let k = parse_key(i);
                if k < 0 { return res; }
                i = k;
                st_state[top] = S_OBJ_EQ;
                continue;
            }
            if st == S_OBJ_EQ {
                if i >= n || src[i] != '=' {
                    fail(ERR_SYNTAX, i, "expected '='");
                    return res;
                }
                i = skip_ws(i + 1);
                st_state[top] = S_OBJ_AFTER;
                expect_value = true;
                continue;
            }
            // S_OBJ_AFTER
            if i >= n {
                fail(ERR_SYNTAX, i, "unexpected end of input, expected ',' or '}'");
                return res;
            }
            if src[i] == ',' {
                i = skip_ws(i + 1);
                st_state[top] = S_OBJ_KEY;
                continue;
            }
            if src[i] == '}' {
                close_frame();
                i++;
                continue;
            }
            if src[i] == '\n' || src[i] == '\r' {
                fail(ERR_SYNTAX, i, "newline not allowed in inline table");
                return res;
            }
            fail(ERR_SYNTAX, i, "expected ',' or '}'");
            return res;
        }

        // K_ARRAY
        i = skip_ws_nl(i);
        if st == S_ARR_ITEM {
            if i < n && src[i] == ']' {
                close_frame();
                i++;
                continue;
            }
            if i >= n {
                fail(ERR_SYNTAX, i, "unexpected end of input, expected value or ']'");
                return res;
            }
            st_state[top] = S_ARR_AFTER;
            expect_value = true;
            continue;
        }
        // S_ARR_AFTER
        if i >= n {
            fail(ERR_SYNTAX, i, "unexpected end of input, expected ',' or ']'");
            return res;
        }
        if src[i] == ',' {
            i = skip_ws_nl(i + 1);
            st_state[top] = S_ARR_ITEM;
            continue;
        }
        if src[i] == ']' {
            close_frame();
            i++;
            continue;
        }
        fail(ERR_SYNTAX, i, "expected ',' or ']'");
        return res;
    }

    var h: i64 = 0;
    while h < header_depth {
        emit(EventKind.SectionEnd, 0, 0, false, false, false);
        h++;
    }
    return res;
}
