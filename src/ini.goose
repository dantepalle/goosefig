// INI frontend: emits the shared core event stream.
//
// Line rules: a line is [key] "=" or ":" value, a [section] header, a blank
// line, or a comment starting with '#' or ';'. A '#' or ';' outside quotes
// starts an inline comment when it is at the value's first byte or follows a
// blank. Values may be bare, '...' (literal) or "..." (basic escapes).
// Line breaks may be LF, CR or CRLF.

import std;
import .core;

fn parse_ini(src: const u8[:]) -> Config {
    var res = Config { format: Format.Ini, src: src, err: Error { .. }, events: [] };
    let bad_utf8 = utf8_error_at(src);
    if bad_utf8 >= 0 {
        res.err = make_error(src, ERR_INVALID_UTF8, bad_utf8, "invalid UTF-8");
        return res;
    }
    var in_section = false;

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

    fn skip_blanks(from: i64, end: i64) -> i64 {
        var i = from;
        while i < end && (src[i] == ' ' || src[i] == '\t') { i++; }
        return i;
    }

    // Trims trailing blanks from [start, end).
    fn trim_end(start: i64, end: i64) -> i64 {
        var e = end;
        while e > start && (src[e - 1] == ' ' || src[e - 1] == '\t') { e--; }
        return e;
    }

    fn is_comment(c: u8) -> bool { return c == '#' || c == ';'; }

    // Bare value kind by content. Quoted values are always String. Only
    // tokens that can start a number go to the number parsers, so plain
    // words (the common case) stay cheap.
    fn classify(start: i64, end: i64) -> EventKind {
        let text = src[start..end];
        if text == "true" || text == "false" { return EventKind.Bool; }
        let c = text[0];
        if (c >= '0' && c <= '9') || c == '+' || c == '-' || c == '.' {
            let iv, iok = parse_int(text);
            if iok { return EventKind.Int; }
            let fv, fok = parse_flt(text);
            if fok { return EventKind.Float; }
        }
        return EventKind.String;
    }

    // A quoted value starting at `j`. Checks escapes and trailing text, then
    // emits the String event with the raw span between the quotes.
    fn parse_quoted(j: i64, end: i64, quote: u8) -> bool {
        var k = j + 1;
        var closed: i64 = -1;
        if quote == '"' {
            while k < end {
                let c = src[k];
                if c == '\\' {
                    if k + 1 >= end { break; }
                    let el = escape_len(src, k, end);
                    if el < 0 {
                        fail(ERR_BAD_ESCAPE, k, "bad escape in string");
                        return false;
                    }
                    k += el;
                    continue;
                }
                if c == '"' { closed = k; break; }
                k++;
            }
        } else {
            while k < end {
                if src[k] == '\'' { closed = k; break; }
                k++;
            }
        }
        if closed < 0 {
            fail(ERR_UNTERMINATED_STRING, j, "unterminated string");
            return false;
        }
        let raw_start = j + 1;
        let raw_len = closed - raw_start;
        let after = skip_blanks(closed + 1, end);
        if after < end && !is_comment(src[after]) {
            fail(ERR_SYNTAX, after, "unexpected text after string");
            return false;
        }
        emit(EventKind.String, raw_start, raw_len, true, quote == '"');
        return true;
    }

    // End of a bare value: the line end, or an inline comment.
    fn bare_end(j: i64, end: i64) -> i64 {
        var k = j;
        while k < end {
            let c = src[k];
            if is_comment(c) && (k == j || src[k - 1] == ' ' || src[k - 1] == '\t') { break; }
            k++;
        }
        return trim_end(j, k);
    }

    // Processes one line [ls, le). Returns false when an error was set.
    fn process_line(ls: i64, le: i64) -> bool {
        let i = skip_blanks(ls, le);
        if i >= le { return true; }
        if is_comment(src[i]) { return true; }

        if src[i] == '[' {
            var close: i64 = -1;
            var k = i + 1;
            while k < le {
                if src[k] == ']' { close = k; break; }
                k++;
            }
            if close < 0 {
                fail(ERR_UNCLOSED_SECTION, i, "unclosed section header");
                return false;
            }
            let name_start = skip_blanks(i + 1, close);
            let name_end = trim_end(name_start, close);
            if name_start >= name_end {
                fail(ERR_EMPTY_SECTION, i, "empty section name");
                return false;
            }
            let after = skip_blanks(close + 1, le);
            if after < le && !is_comment(src[after]) {
                fail(ERR_SYNTAX, after, "unexpected text after section header");
                return false;
            }
            if in_section { emit(EventKind.SectionEnd, 0, 0, false, false); }
            emit(EventKind.SectionStart, name_start, name_end - name_start, false, false);
            in_section = true;
            return true;
        }

        // key = value, or key: value
        var sep: i64 = -1;
        var k = i;
        while k < le {
            if src[k] == '=' || src[k] == ':' { sep = k; break; }
            k++;
        }
        if sep < 0 {
            fail(ERR_MISSING_SEPARATOR, i, "expected '=' or ':'");
            return false;
        }
        let key_end = trim_end(i, sep);
        if key_end <= i {
            fail(ERR_EMPTY_KEY, i, "empty key");
            return false;
        }
        let key_len = key_end - i;
        let j = skip_blanks(sep + 1, le);

        emit(EventKind.Key, i, key_len, false, false);
        if j >= le {
            emit(EventKind.String, le, 0, false, false);
            return true;
        }
        if src[j] == '"' || src[j] == '\'' {
            return parse_quoted(j, le, src[j]);
        }
        let ve = bare_end(j, le);
        if ve <= j {
            emit(EventKind.String, j, 0, false, false);
            return true;
        }
        emit(classify(j, ve), j, ve - j, false, false);
        return true;
    }

    var ls: i64 = bom_len(src);
    while ls < src.len {
        var le = ls;
        while le < src.len && src[le] != '\n' && src[le] != '\r' { le++; }
        if !process_line(ls, le) { return res; }
        if le < src.len {
            if src[le] == '\r' && le + 1 < src.len && src[le + 1] == '\n' {
                ls = le + 2;
            } else {
                ls = le + 1;
            }
        } else {
            ls = le;
        }
    }
    if in_section { emit(EventKind.SectionEnd, 0, 0, false, false); }
    return res;
}
