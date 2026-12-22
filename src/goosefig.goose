// goosefig public API: format detection, parse, dot-path typed getters and
// layered lookup over the INI, JSON and TOML frontends.
//
// A Config keeps the caller-owned input slice and the flat event list; no
// value is copied during parse. Getters use no heap: path resolution walks a
// small fixed stack and compares key bytes while decoding escapes on the fly.
// Only get_str writes to a caller-owned scratch buffer.

import std;
import .core;
import .ini;
import .json;
import .toml;

// Maximum path depth a getter can resolve. Deep enough for MAX_NESTING
// containers plus dotted-key prefixes.
let PATH_STACK_MAX = 80;

// --- Format detection -----------------------------------------------------

fn ci_ends_with(s: const u8[:], suffix: const u8[:]) -> bool {
    if s.len < suffix.len { return false; }
    let off = s.len - suffix.len;
    var i: i64 = 0;
    while i < suffix.len {
        var a = s[off + i];
        var b = suffix[i];
        if a >= 'A' && a <= 'Z' { a = a + 32; }
        if b >= 'A' && b <= 'Z' { b = b + 32; }
        if a != b { return false; }
        i++;
    }
    return true;
}

// Skips blanks, line breaks and '#'/';' comment lines.
fn sniff_skip(src: const u8[:], from: i64) -> i64 {
    var i = from;
    while i < src.len {
        let c = src[i];
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' { i++; continue; }
        if c == '#' || c == ';' {
            while i < src.len && src[i] != '\n' && src[i] != '\r' { i++; }
            continue;
        }
        break;
    }
    return i;
}

// True when the line at `at` (src[at] == '[') looks like a TOML table header:
// [[name]] or [name] with a bare name (letter, '_' or '-'), no commas, and
// the line ends with ']'. '[' followed by a digit or quote is treated as a
// JSON array.
fn sniff_header_line(src: const u8[:], at: i64) -> bool {
    var k = at + 1;
    if k < src.len && src[k] == '[' { k++; }
    while k < src.len && (src[k] == ' ' || src[k] == '\t') { k++; }
    if k >= src.len { return false; }
    let c = src[k];
    let name_start = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_' || c == '-';
    if !name_start { return false; }
    var e = k;
    var has_comma = false;
    while e < src.len && src[e] != '\n' && src[e] != '\r' && src[e] != '#' {
        if src[e] == ',' { has_comma = true; }
        e++;
    }
    if has_comma { return false; }
    while e > k && (src[e - 1] == ' ' || src[e - 1] == '\t') { e--; }
    return e > k && src[e - 1] == ']';
}

// True when any line from `from` on uses ':' as the key separator before '='.
// That is the INI-only form, so the file is not TOML.
fn sniff_has_colon_key(src: const u8[:], from: i64) -> bool {
    var i = from;
    while i < src.len {
        var le = i;
        while le < src.len && src[le] != '\n' && src[le] != '\r' { le++; }
        var a = i;
        while a < le && (src[a] == ' ' || src[a] == '\t') { a++; }
        if a < le && src[a] != '#' && src[a] != ';' && src[a] != '[' {
            var k = a;
            while k < le && src[k] != '=' && src[k] != ':' { k++; }
            if k < le && src[k] == ':' { return true; }
        }
        i = le + 1;
    }
    return false;
}

// Format from the path extension first (.ini, .json, .toml, any case), then
// from the content: '{' and JSON arrays are JSON, a table header is TOML
// unless a ':' key separator is present, 'key = value' is INI.
fn detect_format(path_hint: const u8[:], bytes: const u8[:]) -> Format {
    if ci_ends_with(path_hint, ".ini") { return Format.Ini; }
    if ci_ends_with(path_hint, ".json") { return Format.Json; }
    if ci_ends_with(path_hint, ".toml") { return Format.Toml; }
    let i = sniff_skip(bytes, bom_len(bytes));
    if i >= bytes.len { return Format.Ini; }
    let c = bytes[i];
    if c == '{' { return Format.Json; }
    if c == '[' {
        if sniff_header_line(bytes, i) {
            if sniff_has_colon_key(bytes, i) { return Format.Ini; }
            return Format.Toml;
        }
        return Format.Json;
    }
    var le = i;
    while le < bytes.len && bytes[le] != '\n' && bytes[le] != '\r' { le++; }
    var k = i;
    while k < le && bytes[k] != '=' && bytes[k] != ':' { k++; }
    if k < le { return Format.Ini; }
    return Format.Json;
}

// --- Parse ----------------------------------------------------------------

fn parse_as(src: const u8[:], fmt: Format) -> Config {
    if fmt == Format.Json { return parse_json(src); }
    if fmt == Format.Toml { return parse_toml(src); }
    return parse_ini(src);
}

// Parses `src` with the format from `path_hint` (or content sniffing when the
// extension is unknown). Check `cfg.err.code` before reading values.
fn parse(src: const u8[:], path_hint: const u8[:]) -> Config {
    let fmt = detect_format(path_hint, src);
    return parse_as(src, fmt);
}

// --- Path resolution ------------------------------------------------------

// Matches one UTF-8 code point against `path` from `from`. Returns the new
// offset, or -1 on mismatch.
fn match_cp(cp: i64, path: const u8[:], from: i64) -> i64 {
    var pos = from;
    if cp < 0x80 {
        if pos >= path.len || path[pos] != cp as u8 { return -1; }
        return pos + 1;
    }
    if cp < 0x800 {
        if pos + 1 >= path.len { return -1; }
        if path[pos] != (0xC0 + (cp >> 6)) as u8 { return -1; }
        if path[pos + 1] != (0x80 + (cp & 63)) as u8 { return -1; }
        return pos + 2;
    }
    if cp < 0x10000 {
        if pos + 2 >= path.len { return -1; }
        if path[pos] != (0xE0 + (cp >> 12)) as u8 { return -1; }
        if path[pos + 1] != (0x80 + ((cp >> 6) & 63)) as u8 { return -1; }
        if path[pos + 2] != (0x80 + (cp & 63)) as u8 { return -1; }
        return pos + 3;
    }
    if pos + 3 >= path.len { return -1; }
    if path[pos] != (0xF0 + (cp >> 18)) as u8 { return -1; }
    if path[pos + 1] != (0x80 + ((cp >> 12) & 63)) as u8 { return -1; }
    if path[pos + 2] != (0x80 + ((cp >> 6) & 63)) as u8 { return -1; }
    if path[pos + 3] != (0x80 + (cp & 63)) as u8 { return -1; }
    return pos + 4;
}

// Matches one key segment against `path` from `from`. Quoted escaped keys
// are decoded on the fly (no scratch buffer). Returns the new path offset,
// or -1 on mismatch.
fn match_seg(src: const u8[:], seg: TomlKeySeg, path: const u8[:], from: i64) -> i64 {
    var pos = from;
    let raw = span_bytes(src, Span { start: seg.start, len: seg.len });
    let decode = seg.quoted && seg.escaped;
    var k: i64 = 0;
    while k < raw.len {
        let c = raw[k];
        if !decode || c != '\\' {
            if pos >= path.len || path[pos] != c { return -1; }
            pos++;
            k++;
            continue;
        }
        k++;
        if k >= raw.len { return -1; }
        let e = raw[k];
        k++;
        var cp: i64 = 0;
        if e == '\\' { cp = 92; }
        else if e == '"' { cp = 34; }
        else if e == '\'' { cp = 39; }
        else if e == '/' { cp = 47; }
        else if e == 'n' { cp = 10; }
        else if e == 't' { cp = 9; }
        else if e == 'r' { cp = 13; }
        else if e == '0' { cp = 0; }
        else if e == 'b' { cp = 8; }
        else if e == 'f' { cp = 12; }
        else if e == 'x' {
            let v, ok = hex_digits(raw, k, 2);
            if !ok { return -1; }
            cp = v;
            k += 2;
        } else if e == 'u' || e == 'U' {
            if e == 'u' {
                let v, ok = hex_digits(raw, k, 4);
                if !ok { return -1; }
                cp = v;
                k += 4;
                if cp >= 0xD800 && cp <= 0xDBFF {
                    if k + 6 > raw.len || raw[k] != '\\' || raw[k + 1] != 'u' { return -1; }
                    let lo, lok = hex_digits(raw, k + 2, 4);
                    if !lok || lo < 0xDC00 || lo > 0xDFFF { return -1; }
                    k += 6;
                    cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00);
                } else if cp >= 0xDC00 && cp <= 0xDFFF {
                    return -1;
                }
            } else {
                let v, ok = hex_digits(raw, k, 8);
                if !ok || v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) { return -1; }
                cp = v;
                k += 8;
            }
        } else {
            return -1;
        }
        pos = match_cp(cp, path, pos);
        if pos < 0 { return -1; }
    }
    return pos;
}

// True when the stack segments, in order, spell exactly `path`.
// A segment for an anonymous array element (len < 0) never matches.
fn path_match(src: const u8[:], stack: TomlKeySeg[..80]&, path: const u8[:]) -> bool {
    var pos: i64 = 0;
    var i: i64 = 0;
    while i < stack.len {
        let seg = stack[i];
        if seg.len < 0 { return false; }
        pos = match_seg(src, seg, path, pos);
        if pos < 0 { return false; }
        if i + 1 < stack.len {
            if pos >= path.len || path[pos] != '.' { return false; }
            pos++;
        }
        i++;
    }
    return pos == path.len;
}

// Index of the first event whose resolved dot path equals `path`, or -1.
// With `values_only`, Key/SectionStart/ArrayStart events are skipped and only
// value events (String, Int, Float, Bool, Null) match. Uses no heap.
fn find_match(cfg: Config&, path: const u8[:], values_only: bool) -> i32 {
    var stack: TomlKeySeg[..80] = [];
    var has_pending = false;
    var pending = TomlKeySeg { start: 0, len: 0, quoted: false, escaped: false };
    var k: i64 = 0;
    while k < cfg.events.len {
        let ev = cfg.events[k];
        if ev.kind == EventKind.SectionStart {
            if stack.len < PATH_STACK_MAX {
                stack.push(TomlKeySeg { start: ev.span.start, len: ev.span.len, quoted: ev.quoted, escaped: ev.escaped });
            }
            if !values_only && path_match(cfg.src, stack, path) { return k as i32; }
            k++;
            continue;
        }
        if ev.kind == EventKind.SectionEnd || ev.kind == EventKind.ArrayEnd {
            if stack.len > 0 { stack.pop(); }
            if ev.kind == EventKind.ArrayEnd { has_pending = false; }
            k++;
            continue;
        }
        if ev.kind == EventKind.ArrayStart {
            var matched = false;
            if has_pending {
                if stack.len < PATH_STACK_MAX {
                    stack.push(TomlKeySeg { start: pending.start, len: pending.len, quoted: pending.quoted, escaped: pending.escaped });
                    matched = path_match(cfg.src, stack, path);
                    stack.pop();
                }
                has_pending = false;
            }
            if matched && !values_only { return k as i32; }
            // Anonymous frame: values inside an array are not addressable.
            if stack.len < PATH_STACK_MAX {
                stack.push(TomlKeySeg { start: 0, len: -1, quoted: false, escaped: false });
            }
            k++;
            continue;
        }
        if ev.kind == EventKind.Key {
            pending = TomlKeySeg { start: ev.span.start, len: ev.span.len, quoted: ev.quoted, escaped: ev.escaped };
            has_pending = true;
            if !values_only && stack.len < PATH_STACK_MAX {
                stack.push(pending);
                let m = path_match(cfg.src, stack, path);
                stack.pop();
                if m { return k as i32; }
            }
            k++;
            continue;
        }
        // Value event: String, Int, Float, Bool or Null.
        if has_pending {
            var vm = false;
            if stack.len < PATH_STACK_MAX {
                stack.push(TomlKeySeg { start: pending.start, len: pending.len, quoted: pending.quoted, escaped: pending.escaped });
                vm = path_match(cfg.src, stack, path);
                stack.pop();
            }
            has_pending = false;
            if vm { return k as i32; }
        }
        k++;
    }
    return -1;
}

// --- Value decoding -------------------------------------------------------

fn copy_bytes(raw: const u8[:], out: u8[>..]&) {
    var i: i64 = 0;
    while i < raw.len {
        out.push(raw[i]);
        i++;
    }
}

// Decodes a String event into `out` (raw bytes copied, escapes decoded).
fn put_string(cfg: Config&, ev: Event, out: u8[>..]&) {
    out.clear();
    let raw = span_bytes(cfg.src, ev.span);
    if !ev.quoted || (!ev.escaped && !ev.multiline) {
        copy_bytes(raw, out);
        return;
    }
    if cfg.format == Format.Toml {
        // escaped is set only for basic strings with a backslash. Multiline
        // literals keep backslashes as text, so they are copied raw.
        if ev.escaped {
            decode_toml_string(raw, ev.multiline, out);
        } else {
            copy_bytes(raw, out);
        }
        return;
    }
    if ev.escaped {
        decode_escapes(raw, out);
        return;
    }
    copy_bytes(raw, out);
}

// Integers with TOML rules: '_' separators, 0x/0o/0b prefixes, optional sign.
fn parse_toml_int(raw: const u8[:]) -> i64, bool {
    var buf: u8[>..] = [];
    var i: i64 = 0;
    while i < raw.len {
        if raw[i] != '_' { buf.push(raw[i]); }
        i++;
    }
    if buf.len == 0 { return 0, false; }
    var neg = false;
    var p: i64 = 0;
    if buf[0] == '-' { neg = true; p = 1; }
    else if buf[0] == '+' { p = 1; }
    if p + 1 < buf.len && buf[p] == '0' && (buf[p + 1] == 'x' || buf[p + 1] == 'o' || buf[p + 1] == 'b') {
        if p > 0 { return 0, false; }
        var base: i64 = 16;
        if buf[p + 1] == 'o' { base = 8; }
        else if buf[p + 1] == 'b' { base = 2; }
        var v: i64 = 0;
        var k = p + 2;
        while k < buf.len {
            let d = ascii::hex_value(buf[k]);
            if d < 0 || d >= base { return 0, false; }
            v = v * base + d;
            k++;
        }
        return v, true;
    }
    if p >= buf.len { return 0, false; }
    var v: i64 = 0;
    var k = p;
    while k < buf.len {
        let c = buf[k];
        if c < '0' || c > '9' { return 0, false; }
        v = v * 10 + (c - '0');
        k++;
    }
    if neg { v = -v; }
    return v, true;
}

// --- Typed getters --------------------------------------------------------

fn get_str(cfg: Config&, path: const u8[:], def: const u8[:], out: u8[>..]&) -> bool {
    let idx = find_match(cfg, path, true);
    out.clear();
    if idx >= 0 && cfg.events[idx].kind == EventKind.String {
        put_string(cfg, cfg.events[idx], out);
        return true;
    }
    copy_bytes(def, out);
    return false;
}

fn get_int(cfg: Config&, path: const u8[:], def: i64) -> i64 {
    let idx = find_match(cfg, path, true);
    if idx < 0 { return def; }
    let ev = cfg.events[idx];
    if !(ev.kind == EventKind.Int) { return def; }
    let raw = span_bytes(cfg.src, ev.span);
    if cfg.format == Format.Toml {
        let v, ok = parse_toml_int(raw);
        if ok { return v; }
        return def;
    }
    let v, ok = parse_int(raw);
    if ok { return v; }
    return def;
}

fn get_float(cfg: Config&, path: const u8[:], def: f64) -> f64 {
    let idx = find_match(cfg, path, true);
    if idx < 0 { return def; }
    let ev = cfg.events[idx];
    if !(ev.kind == EventKind.Float) { return def; }
    let raw = span_bytes(cfg.src, ev.span);
    if cfg.format == Format.Toml {
        var buf: u8[>..] = [];
        var i: i64 = 0;
        while i < raw.len {
            if raw[i] != '_' && raw[i] != '+' { buf.push(raw[i]); }
            i++;
        }
        if buf == "-nan" {
            buf.clear();
            buf.push('n');
            buf.push('a');
            buf.push('n');
        }
        let v, ok = parse_flt(buf);
        if ok { return v; }
        return def;
    }
    let v, ok = parse_flt(raw);
    if ok { return v; }
    return def;
}

fn get_bool(cfg: Config&, path: const u8[:], def: bool) -> bool {
    let idx = find_match(cfg, path, true);
    if idx < 0 { return def; }
    let ev = cfg.events[idx];
    if !(ev.kind == EventKind.Bool) { return def; }
    let raw = span_bytes(cfg.src, ev.span);
    if raw == "true" { return true; }
    if raw == "false" { return false; }
    return def;
}

fn has_key(cfg: Config&, path: const u8[:]) -> bool {
    return find_match(cfg, path, false) >= 0;
}

// --- Layered lookup -------------------------------------------------------

// True when the override has a value for `path` and parsed without error.
fn over_has(over: Config&, path: const u8[:]) -> bool {
    return over.err.code == 0 && find_match(over, path, true) >= 0;
}

fn layer_has_key(base: Config&, over: Config&, path: const u8[:]) -> bool {
    if over.err.code == 0 && has_key(over, path) { return true; }
    return has_key(base, path);
}

fn layer_get_str(base: Config&, over: Config&, path: const u8[:], def: const u8[:], out: u8[>..]&) -> bool {
    if over_has(over, path) { return get_str(over, path, def, out); }
    return get_str(base, path, def, out);
}

fn layer_get_int(base: Config&, over: Config&, path: const u8[:], def: i64) -> i64 {
    if over_has(over, path) { return get_int(over, path, def); }
    return get_int(base, path, def);
}

fn layer_get_float(base: Config&, over: Config&, path: const u8[:], def: f64) -> f64 {
    if over_has(over, path) { return get_float(over, path, def); }
    return get_float(base, path, def);
}

fn layer_get_bool(base: Config&, over: Config&, path: const u8[:], def: bool) -> bool {
    if over_has(over, path) { return get_bool(over, path, def); }
    return get_bool(base, path, def);
}
