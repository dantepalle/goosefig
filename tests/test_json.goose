// Phase 2 tests: JSON frontend (RFC 8259).
// Run from the repo root: goose tests/test_json.goose

import std;
import os;
import goosefig from "../src";

var passed = 0;
var failed = 0;

fn ok(cond: bool, name: const u8[:]) {
    if cond {
        passed++;
    } else {
        failed++;
        print("FAIL: ", name);
    }
}

fn eq_int(got: i64, want: i64, name: const u8[:]) {
    if got == want {
        passed++;
    } else {
        failed++;
        print("FAIL: ", name, ": got ", got, ", want ", want);
    }
}

fn eq_str(got: const u8[:], want: const u8[:], name: const u8[:]) {
    if got == want {
        passed++;
    } else {
        failed++;
        print("FAIL: ", name, ": got '", got, "', want '", want, "'");
    }
}

fn check_event(src: const u8[:], ev: Event, kind: EventKind, text: const u8[:], name: const u8[:]) {
    if !(ev.kind == kind) {
        failed++;
        print("FAIL: ", name, ": kind ", ev.kind, ", want ", kind);
        return;
    }
    let bytes = span_bytes(src, ev.span);
    if bytes != text {
        failed++;
        print("FAIL: ", name, ": text '", bytes, "', want '", text, "'");
        return;
    }
    passed++;
}

fn check_err(e: Error, code: i32, line: i32, col: i32, name: const u8[:]) {
    if e.code != code {
        failed++;
        print("FAIL: ", name, ": code ", e.code, ", want ", code, " (", e, ")");
        return;
    }
    if e.line != line || e.col != col {
        failed++;
        print("FAIL: ", name, ": at ", e.line, ":", e.col, ", want ", line, ":", col);
        return;
    }
    passed++;
}

fn read_text(path: const u8[:]) -> u8[>..] {
    var buf: u8[>..] = [];
    if !read_file(path, buf) {
        failed++;
        print("FAIL: cannot read ", path);
    }
    return buf;
}

// --- Tests ----------------------------------------------------------------

fn test_root_scalars() {
    let src = "  true \n";
    let r = parse_json(src);
    eq_int(r.err.code, 0, "root bool ok");
    eq_int(r.events.len, 1, "root bool event count");
    check_event(src, r.events[0], EventKind.Bool, "true", "root true");

    check_event("false", parse_json("false").events[0], EventKind.Bool, "false", "root false");
    check_event("null", parse_json("null").events[0], EventKind.Null, "null", "root null");

    let q = "\"hi\"";
    let rq = parse_json(q);
    eq_int(rq.err.code, 0, "root string ok");
    check_event(q, rq.events[0], EventKind.String, "hi", "root string");
    ok(rq.events[0].quoted && !rq.events[0].escaped, "root string flags");

    check_event("-0", parse_json("-0").events[0], EventKind.Int, "-0", "negative zero is int");
    check_event("0", parse_json("0").events[0], EventKind.Int, "0", "zero is int");
    check_event("42", parse_json("42").events[0], EventKind.Int, "42", "int");
    check_event("123456789012345", parse_json("123456789012345").events[0], EventKind.Int, "123456789012345", "long int");
    check_event("1.5", parse_json("1.5").events[0], EventKind.Float, "1.5", "float");
    check_event("1e3", parse_json("1e3").events[0], EventKind.Float, "1e3", "exponent float");
    check_event("1E+3", parse_json("1E+3").events[0], EventKind.Float, "1E+3", "upper exponent");
    check_event("-2.5e-2", parse_json("-2.5e-2").events[0], EventKind.Float, "-2.5e-2", "negative exponent float");
    check_event("1e-0", parse_json("1e-0").events[0], EventKind.Float, "1e-0", "exponent zero");
}

fn test_objects_and_arrays() {
    let src = "{\"a\": 1, \"b\": {\"c\": \"x\", \"d\": [1, 2.5, true, null]}, \"e\": {}, \"f\": []}";
    let r = parse_json(src);
    eq_int(r.err.code, 0, "object parse ok");
    eq_int(r.events.len, 18, "object event count");
    check_event(src, r.events[0], EventKind.Key, "a", "key a");
    ok(r.events[0].quoted && !r.events[0].escaped, "key flags");
    check_event(src, r.events[1], EventKind.Int, "1", "value 1");
    check_event(src, r.events[2], EventKind.SectionStart, "b", "section b");
    check_event(src, r.events[3], EventKind.Key, "c", "key c");
    check_event(src, r.events[4], EventKind.String, "x", "value x");
    check_event(src, r.events[5], EventKind.Key, "d", "key d");
    check_event(src, r.events[6], EventKind.ArrayStart, "", "array start");
    check_event(src, r.events[7], EventKind.Int, "1", "array int");
    check_event(src, r.events[8], EventKind.Float, "2.5", "array float");
    check_event(src, r.events[9], EventKind.Bool, "true", "array bool");
    check_event(src, r.events[10], EventKind.Null, "null", "array null");
    check_event(src, r.events[11], EventKind.ArrayEnd, "", "array end");
    check_event(src, r.events[12], EventKind.SectionEnd, "", "section end b");
    check_event(src, r.events[13], EventKind.SectionStart, "e", "empty section e");
    check_event(src, r.events[14], EventKind.SectionEnd, "", "empty section end");
    check_event(src, r.events[15], EventKind.Key, "f", "key f");
    check_event(src, r.events[16], EventKind.ArrayStart, "", "empty array start");
    check_event(src, r.events[17], EventKind.ArrayEnd, "", "empty array end");

    // Object inside an array has no key: empty SectionStart.
    let src2 = "[1, {\"x\": 2}, [3]]";
    let r2 = parse_json(src2);
    eq_int(r2.err.code, 0, "array with object ok");
    eq_int(r2.events.len, 10, "array with object event count");
    check_event(src2, r2.events[0], EventKind.ArrayStart, "", "outer array start");
    check_event(src2, r2.events[1], EventKind.Int, "1", "outer int");
    check_event(src2, r2.events[2], EventKind.SectionStart, "", "array object section");
    check_event(src2, r2.events[3], EventKind.Key, "x", "array object key");
    check_event(src2, r2.events[4], EventKind.Int, "2", "array object value");
    check_event(src2, r2.events[5], EventKind.SectionEnd, "", "array object end");
    check_event(src2, r2.events[6], EventKind.ArrayStart, "", "inner array start");
    check_event(src2, r2.events[7], EventKind.Int, "3", "inner array int");
    check_event(src2, r2.events[8], EventKind.ArrayEnd, "", "inner array end");
    check_event(src2, r2.events[9], EventKind.ArrayEnd, "", "outer array end");

    // Object inside an object inside an array.
    let src3 = "[{\"a\": {\"b\": 1}}]";
    let r3 = parse_json(src3);
    eq_int(r3.err.code, 0, "nested object in array ok");
    eq_int(r3.events.len, 8, "nested object in array event count");
    check_event(src3, r3.events[1], EventKind.SectionStart, "", "array element section");
    check_event(src3, r3.events[2], EventKind.SectionStart, "a", "nested section a");
    check_event(src3, r3.events[3], EventKind.Key, "b", "nested key b");
    check_event(src3, r3.events[4], EventKind.Int, "1", "nested value");
    check_event(src3, r3.events[5], EventKind.SectionEnd, "", "nested end a");
    check_event(src3, r3.events[6], EventKind.SectionEnd, "", "array element end");
    check_event(src3, r3.events[7], EventKind.ArrayEnd, "", "array end");
}

fn test_strings_and_escapes() {
    let src = "\"a\\nb\\t\\\"c\\\\d\\/e\\u00e9\\uD83D\\uDE00\"";
    let r = parse_json(src);
    eq_int(r.err.code, 0, "escaped string ok");
    eq_int(r.events.len, 1, "escaped string event count");
    check_event(src, r.events[0], EventKind.String, "a\\nb\\t\\\"c\\\\d\\/e\\u00e9\\uD83D\\uDE00", "raw string body kept");
    ok(r.events[0].quoted && r.events[0].escaped, "escaped string flags");
    var dec: u8[>..] = [];
    let bad = decode_escapes(span_bytes(src, r.events[0].span), dec);
    eq_int(bad, -1, "string body decodes");
    eq_str(dec, "a\nb\t\"c\\d/e\xC3\xA9\xF0\x9F\x98\x80", "decoded string bytes");

    // Escaped key.
    let src2 = "{\"a\\u0062\": 1}";
    let r2 = parse_json(src2);
    eq_int(r2.err.code, 0, "escaped key ok");
    check_event(src2, r2.events[0], EventKind.Key, "a\\u0062", "raw key kept");
    ok(r2.events[0].quoted && r2.events[0].escaped, "escaped key flags");
    var kd: u8[>..] = [];
    eq_int(decode_escapes(span_bytes(src2, r2.events[0].span), kd), -1, "key decodes");
    eq_str(kd, "ab", "decoded key");

    // Every simple escape.
    let src3 = "\"\\/\\b\\f\\n\\r\\t\\\"\\\\\"";
    let r3 = parse_json(src3);
    eq_int(r3.err.code, 0, "simple escapes ok");
    ok(r3.events[0].escaped, "simple escapes flagged");
    var sd: u8[>..] = [];
    eq_int(decode_escapes(span_bytes(src3, r3.events[0].span), sd), -1, "simple escapes decode");
    eq_str(sd, "/\x08\x0C\n\r\t\"\\", "simple escape bytes");
}

fn test_decode_escapes_json() {
    var out: u8[>..] = [];
    eq_int(decode_escapes("\\/", out), -1, "slash escape ok");
    eq_str(out, "/", "slash escape byte");
    out.clear();
    eq_int(decode_escapes("\\uD83D\\uDE00", out), -1, "surrogate pair ok");
    eq_str(out, "\xF0\x9F\x98\x80", "surrogate pair bytes");
    out.clear();
    eq_int(decode_escapes("\\uD83D", out), 0, "lone high surrogate rejected");
    eq_int(decode_escapes("\\uDE00", out), 0, "lone low surrogate rejected");
    eq_int(decode_escapes("\\uD83D\\u0041", out), 0, "wrong low surrogate rejected");
    eq_int(decode_escapes("\\uD83Dx", out), 0, "high surrogate without escape rejected");
}

fn test_control_chars() {
    let r1 = parse_json("\"a\nb\"");
    check_err(r1.err, ERR_SYNTAX, 1, 3, "raw newline in string rejected");

    let r2 = parse_json("\"a\tb\"");
    check_err(r2.err, ERR_SYNTAX, 1, 3, "raw tab in string rejected");

    let r3 = parse_json("\"a\x01b\"");
    check_err(r3.err, ERR_SYNTAX, 1, 3, "raw 0x01 in string rejected");

    let r4 = parse_json("{\"a\nb\": 1}");
    check_err(r4.err, ERR_SYNTAX, 1, 4, "raw newline in key rejected");
}

fn test_bad_escapes() {
    check_err(parse_json("\"\\q\"").err, ERR_BAD_ESCAPE, 1, 2, "unknown escape \\q");
    check_err(parse_json("\"\\x41\"").err, ERR_BAD_ESCAPE, 1, 2, "\\x is not a JSON escape");
    check_err(parse_json("\"\\u12\"").err, ERR_BAD_ESCAPE, 1, 2, "short \\u escape");
    check_err(parse_json("\"\\uD800\"").err, ERR_BAD_ESCAPE, 1, 2, "lone high surrogate escape");
    check_err(parse_json("\"\\uDC00\"").err, ERR_BAD_ESCAPE, 1, 2, "lone low surrogate escape");
    check_err(parse_json("\"\\uD800\\u0041\"").err, ERR_BAD_ESCAPE, 1, 2, "bad surrogate pair");
    check_err(parse_json("\"\\uZZZZ\"").err, ERR_BAD_ESCAPE, 1, 2, "non-hex \\u escape");
    check_err(parse_json("\"abc").err, ERR_UNTERMINATED_STRING, 1, 1, "unterminated string");
    check_err(parse_json("\"abc\\\"").err, ERR_UNTERMINATED_STRING, 1, 1, "escaped closing quote does not close");
    check_err(parse_json("{\"a\\qb\": 1}").err, ERR_BAD_ESCAPE, 1, 4, "bad escape in key");
    check_err(parse_json("{\"a").err, ERR_UNTERMINATED_STRING, 1, 2, "unterminated key");
}

fn test_numbers_invalid() {
    check_err(parse_json("01").err, ERR_SYNTAX, 1, 2, "leading zero");
    check_err(parse_json("00").err, ERR_SYNTAX, 1, 2, "double zero");
    check_err(parse_json("-01").err, ERR_SYNTAX, 1, 3, "negative leading zero");
    check_err(parse_json("+1").err, ERR_SYNTAX, 1, 1, "plus sign rejected");
    check_err(parse_json(".5").err, ERR_SYNTAX, 1, 1, "leading dot rejected");
    check_err(parse_json("1.").err, ERR_SYNTAX, 1, 3, "digit expected after dot");
    check_err(parse_json("1e").err, ERR_SYNTAX, 1, 3, "digit expected after e");
    check_err(parse_json("1e+").err, ERR_SYNTAX, 1, 4, "digit expected after e+");
    check_err(parse_json("-").err, ERR_SYNTAX, 1, 1, "lone minus");
    check_err(parse_json("--1").err, ERR_SYNTAX, 1, 2, "double minus");
    check_err(parse_json("-.5").err, ERR_SYNTAX, 1, 2, "minus dot rejected");
    check_err(parse_json("- 1").err, ERR_SYNTAX, 1, 2, "blank after minus rejected");
    check_err(parse_json("NaN").err, ERR_SYNTAX, 1, 1, "NaN rejected");
    check_err(parse_json("Infinity").err, ERR_SYNTAX, 1, 1, "Infinity rejected");
    check_err(parse_json("0x10").err, ERR_TRAILING, 1, 2, "hex rejected as trailing data");
    check_err(parse_json("1.2.3").err, ERR_TRAILING, 1, 4, "second dot rejected");
    check_err(parse_json("1e1.5").err, ERR_TRAILING, 1, 4, "dot after exponent rejected");
}

fn test_structural_errors() {
    check_err(parse_json("").err, ERR_SYNTAX, 1, 1, "empty input");
    check_err(parse_json("   \n  ").err, ERR_SYNTAX, 2, 3, "blank input");
    check_err(parse_json("{} x").err, ERR_TRAILING, 1, 4, "trailing garbage");
    check_err(parse_json("truex").err, ERR_TRAILING, 1, 5, "trailing letter");
    check_err(parse_json("{]").err, ERR_SYNTAX, 1, 2, "wrong closing bracket");
    check_err(parse_json("{\"a\" 1}").err, ERR_SYNTAX, 1, 6, "missing colon");
    check_err(parse_json("{\"a\": }").err, ERR_SYNTAX, 1, 7, "missing value");
    check_err(parse_json("{\"a\": 1 \"b\": 2}").err, ERR_SYNTAX, 1, 9, "missing comma in object");
    check_err(parse_json("[1 2]").err, ERR_SYNTAX, 1, 4, "missing comma in array");
    check_err(parse_json("[1,]").err, ERR_SYNTAX, 1, 4, "trailing comma in array");
    check_err(parse_json("{,}").err, ERR_SYNTAX, 1, 2, "comma after opening brace");
    check_err(parse_json("{\"a\":1,}").err, ERR_SYNTAX, 1, 8, "trailing comma in object");
    check_err(parse_json("{").err, ERR_SYNTAX, 1, 2, "truncated object");
    check_err(parse_json("[1,").err, ERR_SYNTAX, 1, 4, "truncated array after comma");
    check_err(parse_json("{\"a\":1").err, ERR_SYNTAX, 1, 7, "missing closing brace");
    check_err(parse_json("{\"a\":").err, ERR_SYNTAX, 1, 6, "truncated after colon");
    check_err(parse_json("{\"a\": 1 // c}").err, ERR_SYNTAX, 1, 9, "comments not allowed");
    check_err(parse_json("{'a': 1}").err, ERR_SYNTAX, 1, 2, "single quoted key rejected");
    check_err(parse_json("tru").err, ERR_SYNTAX, 1, 1, "short literal rejected");
    check_err(parse_json("[true false]").err, ERR_SYNTAX, 1, 7, "missing comma after literal");
    check_err(parse_json("{\"a\": tru}").err, ERR_SYNTAX, 1, 7, "bad literal in object");
}

fn test_nesting() {
    var s: u8[>..] = [];
    for k in 64 { s.push('['); }
    for k in 64 { s.push(']'); }
    let r = parse_json(s);
    eq_int(r.err.code, 0, "depth 64 arrays ok");
    eq_int(r.events.len, 128, "depth 64 array event count");

    var deep: u8[>..] = [];
    for k in 65 { deep.push('['); }
    for k in 65 { deep.push(']'); }
    let r2 = parse_json(deep);
    check_err(r2.err, ERR_NESTING, 1, 65, "65 nested arrays rejected");
    eq_int(r2.err.offset, 64, "nesting error offset");

    var deeper: u8[>..] = [];
    for k in 300 { deeper.push('['); }
    for k in 300 { deeper.push(']'); }
    let r3 = parse_json(deeper);
    check_err(r3.err, ERR_NESTING, 1, 65, "300 nested arrays rejected without panic");

    var objs: u8[>..] = [];
    let open = "{\"a\":";
    for k in 65 {
        var j: i64 = 0;
        while j < open.len { objs.push(open[j]); j++; }
    }
    objs.push('1');
    for k in 65 { objs.push('}'); }
    let r4 = parse_json(objs);
    eq_int(r4.err.code, ERR_NESTING, "65 nested objects rejected");
    eq_int(r4.err.offset, 320, "nested object error offset");
}

fn test_utf8() {
    check_err(parse_json("\"\xFF\"").err, ERR_INVALID_UTF8, 1, 2, "invalid UTF-8 reported with position");
    let r2 = parse_json("{\"a\": \"\xC3\x28\"}");
    check_err(r2.err, ERR_INVALID_UTF8, 1, 8, "invalid UTF-8 in object value");

    let src = "\"héllo € 😀\"";
    let r3 = parse_json(src);
    eq_int(r3.err.code, 0, "valid UTF-8 string ok");
    check_event(src, r3.events[0], EventKind.String, "héllo € 😀", "multibyte string kept");
}

fn test_fixtures() {
    let good = read_text("tests/fixtures/valid/basic.json");
    let r = parse_json(good);
    eq_int(r.err.code, 0, "valid fixture parses");
    eq_int(r.events.len, 14, "valid fixture event count");
    check_event(good, r.events[0], EventKind.SectionStart, "window", "fixture section window");
    check_event(good, r.events[1], EventKind.Key, "title", "fixture key title");
    check_event(good, r.events[2], EventKind.String, "Demo App", "fixture title");
    check_event(good, r.events[3], EventKind.Key, "width", "fixture key width");
    check_event(good, r.events[4], EventKind.Int, "1280", "fixture width");
    check_event(good, r.events[5], EventKind.Key, "height", "fixture key height");
    check_event(good, r.events[6], EventKind.Int, "720", "fixture height");
    check_event(good, r.events[7], EventKind.Key, "vsync", "fixture key vsync");
    check_event(good, r.events[8], EventKind.Bool, "true", "fixture vsync");
    check_event(good, r.events[9], EventKind.SectionEnd, "", "fixture window end");
    check_event(good, r.events[10], EventKind.SectionStart, "audio", "fixture section audio");
    check_event(good, r.events[11], EventKind.Key, "master_volume", "fixture key volume");
    check_event(good, r.events[12], EventKind.Float, "0.8", "fixture volume");
    check_event(good, r.events[13], EventKind.SectionEnd, "", "fixture audio end");

    let bad_escape = read_text("tests/fixtures/invalid/bad_escape.json");
    check_err(parse_json(bad_escape).err, ERR_BAD_ESCAPE, 2, 10, "bad escape fixture");

    let leading_zero = read_text("tests/fixtures/invalid/leading_zero.json");
    check_err(parse_json(leading_zero).err, ERR_SYNTAX, 1, 8, "leading zero fixture");

    let trailing_comma = read_text("tests/fixtures/invalid/trailing_comma.json");
    check_err(parse_json(trailing_comma).err, ERR_SYNTAX, 3, 1, "trailing comma fixture");

    let trailing_garbage = read_text("tests/fixtures/invalid/trailing_garbage.json");
    check_err(parse_json(trailing_garbage).err, ERR_TRAILING, 1, 10, "trailing garbage fixture");

    let truncated = read_text("tests/fixtures/invalid/truncated.json");
    check_err(parse_json(truncated).err, ERR_UNTERMINATED_STRING, 2, 12, "truncated fixture");

    let deep = read_text("tests/fixtures/invalid/deep_nesting.json");
    check_err(parse_json(deep).err, ERR_NESTING, 1, 65, "deep nesting fixture");
}

fn main() {
    test_root_scalars();
    test_objects_and_arrays();
    test_strings_and_escapes();
    test_decode_escapes_json();
    test_control_chars();
    test_bad_escapes();
    test_numbers_invalid();
    test_structural_errors();
    test_nesting();
    test_utf8();
    test_fixtures();

    print(passed, " passed, ", failed, " failed");
    if failed > 0 { exit(1); }
}
