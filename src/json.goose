// JSON frontend (RFC 8259): emits the shared core event stream.
//
// The parser is iterative. An explicit stack of container frames drives it,
// so nesting depth is bounded by MAX_NESTING and never touches the call stack.
//
// Event mapping:
//   { "a": { "b": 1 } }  -> SectionStart("a"), Key("b"), Int("1"), SectionEnd
//   { "a": 1 }           -> Key("a"), Int("1")
//   { "a": [1, 2] }      -> Key("a"), ArrayStart, Int("1"), Int("2"), ArrayEnd
//   [ { "a": 1 } ]       -> ArrayStart, SectionStart(""), Key("a"), Int("1"),
//                           SectionEnd, ArrayEnd
// Strings and keys keep their raw bytes (between the quotes). `escaped` says
// that the raw bytes contain a backslash and need decoding when read.

import std;
import .core;

fn parse_json(src: const u8[:]) -> Config {
    var res = Config { format: Format.Json, src: src, err: Error { .. }, events: [] };
    let bad_utf8 = utf8_error_at(src);
    if bad_utf8 >= 0 {
        res.err = make_error(src, ERR_INVALID_UTF8, bad_utf8, "invalid UTF-8");
        return res;
    }
    let n = src.len;

    // Container stack. kind: 1 = object, 2 = array.
    // Object states: 0 after '{', 1 after ',', 2 after key, 3 after value
    // Array states:  5 after '[', 6 after ',', 7 after value
    // section: 1 when the frame opened a SectionStart that needs a SectionEnd.
    let ST_OBJ_FIRST: i32 = 0;
    let ST_OBJ_KEY: i32 = 1;
    let ST_OBJ_COLON: i32 = 2;
    let ST_OBJ_AFTER: i32 = 3;
    let ST_ARR_FIRST: i32 = 5;
    let ST_ARR_VALUE: i32 = 6;
    let ST_ARR_AFTER: i32 = 7;

    var st_kind: i32[>..] = [];
    var st_state: i32[>..] = [];
    var st_section: i32[>..] = [];

    // Pending object key and scan state.
    var key_start: i64 = 0;
    var key_len: i64 = 0;
    var key_escaped = false;
    var saw_backslash = false;
    var i: i64 = 0;

    fn emit(kind: EventKind, start: i64, len: i64, quoted: bool, escaped: bool) {
        res.events.push(Event {
            kind: kind,
            span: Span { start: start as i32, len: len as i32 },
            quoted: quoted,
            escaped: escaped,
        });
    }

    fn fail(code: i32, at: i64, msg: const u8[:]) {
        res.err = make_error(src, code, at, msg);
    }

    fn skip_ws(from: i64) -> i64 {
        var k = from;
        while k < n && (src[k] == ' ' || src[k] == '\t' || src[k] == '\n' || src[k] == '\r') { k++; }
        return k;
    }

    // Index of the closing quote of the string opened at `j`, or -1 after
    // setting an error. Validates in one pass: no raw control bytes, only
    // RFC 8259 escapes, and \u surrogates must form a valid pair. Sets
    // `saw_backslash` when the body has an escape.
    fn scan_string(j: i64) -> i64 {
        saw_backslash = false;
        var k = j + 1;
        while k < n {
            let c = src[k];
            if c == '"' { return k; }
            if c < 0x20 {
                fail(ERR_SYNTAX, k, "unescaped control character in string");
                return -1;
            }
            if c != '\\' { k++; continue; }
            saw_backslash = true;
            let at = k;
            k++;
            if k >= n {
                fail(ERR_UNTERMINATED_STRING, j, "unterminated string");
                return -1;
            }
            let e = src[k];
            k++;
            if e == '"' || e == '\\' || e == '/' || e == 'b' || e == 'f' || e == 'n' || e == 'r' || e == 't' {
                continue;
            }
            if e != 'u' {
                fail(ERR_BAD_ESCAPE, at, "bad escape in string");
                return -1;
            }
            let v, ok = hex_digits(src, k, 4);
            if !ok {
                fail(ERR_BAD_ESCAPE, at, "bad escape in string");
                return -1;
            }
            k += 4;
            if v >= 0xD800 && v <= 0xDBFF {
                if k + 6 > n || src[k] != '\\' || src[k + 1] != 'u' {
                    fail(ERR_BAD_ESCAPE, at, "bad escape in string");
                    return -1;
                }
                let lo, lok = hex_digits(src, k + 2, 4);
                if !lok || lo < 0xDC00 || lo > 0xDFFF {
                    fail(ERR_BAD_ESCAPE, at, "bad escape in string");
                    return -1;
                }
                k += 6;
            } else if v >= 0xDC00 && v <= 0xDFFF {
                fail(ERR_BAD_ESCAPE, at, "bad escape in string");
                return -1;
            }
        }
        fail(ERR_UNTERMINATED_STRING, j, "unterminated string");
        return -1;
    }

    // Parses the string value opened at `j`. Returns the new offset, or -1.
    fn parse_string_value(j: i64) -> i64 {
        let close = scan_string(j);
        if close < 0 { return -1; }
        emit(EventKind.String, j + 1, close - j - 1, true, saw_backslash);
        return close + 1;
    }

    // Parses the string key opened at `j` into the pending key. Returns the
    // new offset, or -1.
    fn scan_key(j: i64) -> i64 {
        let close = scan_string(j);
        if close < 0 { return -1; }
        key_start = j + 1;
        key_len = close - j - 1;
        key_escaped = saw_backslash;
        return close + 1;
    }

    fn parse_literal(j: i64, lit: const u8[:], kind: EventKind) -> i64 {
        if j + lit.len > n || src[j..j + lit.len] != lit {
            fail(ERR_SYNTAX, j, "invalid literal");
            return -1;
        }
        emit(kind, j, lit.len, false, false);
        return j + lit.len;
    }

    // Scans a JSON number at `j`. Emits Int or Float. Returns the end offset,
    // or -1 after setting an error.
    fn scan_number(j: i64) -> i64 {
        var k = j;
        var is_float = false;
        if k < n && src[k] == '-' { k++; }
        if k >= n { fail(ERR_SYNTAX, j, "invalid number"); return -1; }
        let d0 = src[k];
        if d0 == '0' {
            k++;
            if k < n && src[k] >= '0' && src[k] <= '9' {
                fail(ERR_SYNTAX, k, "leading zero in number");
                return -1;
            }
        } else if d0 >= '1' && d0 <= '9' {
            k++;
            while k < n && src[k] >= '0' && src[k] <= '9' { k++; }
        } else {
            fail(ERR_SYNTAX, k, "invalid number");
            return -1;
        }
        if k < n && src[k] == '.' {
            is_float = true;
            k++;
            if k >= n || src[k] < '0' || src[k] > '9' {
                fail(ERR_SYNTAX, k, "digit expected after decimal point");
                return -1;
            }
            while k < n && src[k] >= '0' && src[k] <= '9' { k++; }
        }
        if k < n && (src[k] == 'e' || src[k] == 'E') {
            is_float = true;
            k++;
            if k < n && (src[k] == '+' || src[k] == '-') { k++; }
            if k >= n || src[k] < '0' || src[k] > '9' {
                fail(ERR_SYNTAX, k, "digit expected in exponent");
                return -1;
            }
            while k < n && src[k] >= '0' && src[k] <= '9' { k++; }
        }
        emit(if is_float { EventKind.Float } else { EventKind.Int }, j, k - j, false, false);
        return k;
    }

    // Pops the top frame and emits its end event.
    fn close_frame() {
        let k = st_kind.len - 1;
        let kind = st_kind[k];
        let section = st_section[k];
        st_kind.pop();
        st_state.pop();
        st_section.pop();
        if kind == 1 {
            if section != 0 { emit(EventKind.SectionEnd, 0, 0, false, false); }
        } else {
            emit(EventKind.ArrayEnd, i, 0, false, false);
        }
    }

    i = skip_ws(bom_len(src));
    var expect_value = true;
    while true {
        if expect_value {
            if i >= n {
                fail(ERR_SYNTAX, i, "unexpected end of input, expected value");
                return res;
            }
            let c = src[i];
            var is_section = false;
            if st_kind.len > 0 {
                let top = st_kind.len - 1;
                if st_kind[top] == 1 && st_state[top] == ST_OBJ_AFTER {
                    // Value of an object member: its key comes first.
                    if c == '{' {
                        emit(EventKind.SectionStart, key_start, key_len, true, key_escaped);
                        is_section = true;
                    } else {
                        emit(EventKind.Key, key_start, key_len, true, key_escaped);
                    }
                }
            }
            if c == '{' {
                if st_kind.len >= MAX_NESTING {
                    fail(ERR_NESTING, i, "nesting too deep");
                    return res;
                }
                if !is_section && st_kind.len > 0 {
                    // Object as an array element: it has no key.
                    emit(EventKind.SectionStart, i, 0, false, false);
                    is_section = true;
                }
                st_kind.push(1);
                st_state.push(ST_OBJ_FIRST);
                if is_section { st_section.push(1); } else { st_section.push(0); }
                expect_value = false;
                i = skip_ws(i + 1);
            } else if c == '[' {
                if st_kind.len >= MAX_NESTING {
                    fail(ERR_NESTING, i, "nesting too deep");
                    return res;
                }
                emit(EventKind.ArrayStart, i, 0, false, false);
                st_kind.push(2);
                st_state.push(ST_ARR_FIRST);
                st_section.push(0);
                expect_value = false;
                i = skip_ws(i + 1);
            } else {
                if c == '"' {
                    i = parse_string_value(i);
                } else if c == '-' || (c >= '0' && c <= '9') {
                    i = scan_number(i);
                } else if c == 't' {
                    i = parse_literal(i, "true", EventKind.Bool);
                } else if c == 'f' {
                    i = parse_literal(i, "false", EventKind.Bool);
                } else if c == 'n' {
                    i = parse_literal(i, "null", EventKind.Null);
                } else {
                    fail(ERR_SYNTAX, i, "unexpected character");
                    return res;
                }
                if i < 0 { return res; }
                expect_value = false;
                i = skip_ws(i);
            }
            continue;
        }

        if st_kind.len == 0 { break; }
        let top = st_kind.len - 1;
        let kk = st_kind[top];
        let st = st_state[top];
        if kk == 1 {
            if st == ST_OBJ_FIRST || st == ST_OBJ_KEY {
                if st == ST_OBJ_FIRST && i < n && src[i] == '}' {
                    close_frame();
                    i = skip_ws(i + 1);
                    continue;
                }
                if i >= n {
                    fail(ERR_SYNTAX, i, "unexpected end of input, expected object key");
                    return res;
                }
                if src[i] != '"' {
                    if st == ST_OBJ_KEY && src[i] == '}' {
                        fail(ERR_SYNTAX, i, "trailing comma in object");
                    } else {
                        fail(ERR_SYNTAX, i, "expected string key");
                    }
                    return res;
                }
                let k = scan_key(i);
                if k < 0 { return res; }
                i = skip_ws(k);
                st_state[top] = ST_OBJ_COLON;
            } else if st == ST_OBJ_COLON {
                if i >= n {
                    fail(ERR_SYNTAX, i, "unexpected end of input, expected ':'");
                    return res;
                }
                if src[i] != ':' {
                    fail(ERR_SYNTAX, i, "expected ':'");
                    return res;
                }
                i = skip_ws(i + 1);
                st_state[top] = ST_OBJ_AFTER;
                expect_value = true;
            } else {
                // ST_OBJ_AFTER: after a member value.
                if i >= n {
                    fail(ERR_SYNTAX, i, "unexpected end of input, expected ',' or '}'");
                    return res;
                }
                if src[i] == ',' {
                    i = skip_ws(i + 1);
                    st_state[top] = ST_OBJ_KEY;
                } else if src[i] == '}' {
                    close_frame();
                    i = skip_ws(i + 1);
                } else {
                    fail(ERR_SYNTAX, i, "expected ',' or '}'");
                    return res;
                }
            }
        } else {
            if st == ST_ARR_FIRST {
                if i < n && src[i] == ']' {
                    close_frame();
                    i = skip_ws(i + 1);
                    continue;
                }
                if i >= n {
                    fail(ERR_SYNTAX, i, "unexpected end of input, expected value or ']'");
                    return res;
                }
                st_state[top] = ST_ARR_AFTER;
                expect_value = true;
            } else if st == ST_ARR_VALUE {
                if i >= n {
                    fail(ERR_SYNTAX, i, "unexpected end of input, expected value");
                    return res;
                }
                if src[i] == ']' {
                    fail(ERR_SYNTAX, i, "trailing comma in array");
                    return res;
                }
                st_state[top] = ST_ARR_AFTER;
                expect_value = true;
            } else {
                // ST_ARR_AFTER: after an element.
                if i >= n {
                    fail(ERR_SYNTAX, i, "unexpected end of input, expected ',' or ']'");
                    return res;
                }
                if src[i] == ',' {
                    i = skip_ws(i + 1);
                    st_state[top] = ST_ARR_VALUE;
                } else if src[i] == ']' {
                    close_frame();
                    i = skip_ws(i + 1);
                } else {
                    fail(ERR_SYNTAX, i, "expected ',' or ']'");
                    return res;
                }
            }
        }
    }

    i = skip_ws(i);
    if i < n {
        fail(ERR_TRAILING, i, "unexpected trailing data");
        return res;
    }
    return res;
}
