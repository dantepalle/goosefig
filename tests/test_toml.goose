// Phase 3 tests: TOML v1.0.0 frontend.
// Run from the repo root: goose tests/test_toml.goose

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

fn decoded(src: const u8[:], ev: Event) -> u8[>..] {
    var out: u8[>..] = [];
    let bad = decode_toml_string(span_bytes(src, ev.span), ev.multiline, out);
    eq_int(bad, -1, "string decodes");
    return out;
}

// --- Tests ----------------------------------------------------------------

fn test_scalars() {
    let src = "b = true\nc = false\ni = 42\nneg = -17\nplus = +99\nz = -0\nhex = 0xDEAD_beef\noct = 0o755\nbin = 0b1101_0101\nf = 3.14\ne = 5e+22\ne2 = 1e06\nsmall = -2E-2\nunder = 1_000.000_1\ninf1 = inf\ninf2 = +inf\ninf3 = -inf\nnan1 = nan\nnan2 = -nan\ns = \"hello\"\nlit = 'C:\\Users\\nodejs\\templates'\nempty = \"\"\n";
    let r = parse_toml(src);
    eq_int(r.err.code, 0, "scalars parse ok");
    eq_int(r.events.len, 44, "scalars event count");
    check_event(src, r.events[0], EventKind.Key, "b", "key b");
    check_event(src, r.events[1], EventKind.Bool, "true", "bool true");
    check_event(src, r.events[3], EventKind.Bool, "false", "bool false");
    check_event(src, r.events[5], EventKind.Int, "42", "int 42");
    check_event(src, r.events[7], EventKind.Int, "-17", "negative int");
    check_event(src, r.events[9], EventKind.Int, "+99", "plus int");
    check_event(src, r.events[11], EventKind.Int, "-0", "negative zero");
    check_event(src, r.events[13], EventKind.Int, "0xDEAD_beef", "hex int");
    check_event(src, r.events[15], EventKind.Int, "0o755", "octal int");
    check_event(src, r.events[17], EventKind.Int, "0b1101_0101", "binary int");
    check_event(src, r.events[19], EventKind.Float, "3.14", "float");
    check_event(src, r.events[21], EventKind.Float, "5e+22", "exponent float");
    check_event(src, r.events[23], EventKind.Float, "1e06", "exponent leading zero");
    check_event(src, r.events[25], EventKind.Float, "-2E-2", "negative exponent float");
    check_event(src, r.events[27], EventKind.Float, "1_000.000_1", "underscored float");
    check_event(src, r.events[29], EventKind.Float, "inf", "inf");
    check_event(src, r.events[31], EventKind.Float, "+inf", "plus inf");
    check_event(src, r.events[33], EventKind.Float, "-inf", "minus inf");
    check_event(src, r.events[35], EventKind.Float, "nan", "nan");
    check_event(src, r.events[37], EventKind.Float, "-nan", "minus nan");
    check_event(src, r.events[39], EventKind.String, "hello", "basic string");
    ok(r.events[39].quoted && !r.events[39].escaped && !r.events[39].multiline, "basic string flags");
    check_event(src, r.events[41], EventKind.String, "C:\\Users\\nodejs\\templates", "literal string raw");
    ok(r.events[41].quoted && !r.events[41].escaped, "literal string flags");
    check_event(src, r.events[43], EventKind.String, "", "empty string");
}

fn test_dotted_keys_and_tables() {
    let src = "[a.b]\nx.y = 1\nz = 2\n\n[[arr]]\nq = 3\n[[arr]]\nq = 4\n";
    let r = parse_toml(src);
    eq_int(r.err.code, 0, "tables parse ok");
    eq_int(r.events.len, 18, "tables event count");
    check_event(src, r.events[0], EventKind.SectionStart, "a", "header a");
    check_event(src, r.events[1], EventKind.SectionStart, "b", "header b");
    check_event(src, r.events[2], EventKind.SectionStart, "x", "dotted prefix x");
    check_event(src, r.events[3], EventKind.Key, "y", "dotted key y");
    check_event(src, r.events[4], EventKind.Int, "1", "dotted value");
    check_event(src, r.events[5], EventKind.SectionEnd, "", "dotted prefix end");
    check_event(src, r.events[6], EventKind.Key, "z", "key z in b");
    check_event(src, r.events[7], EventKind.Int, "2", "value 2");
    check_event(src, r.events[8], EventKind.SectionEnd, "", "header close 1");
    check_event(src, r.events[9], EventKind.SectionEnd, "", "header close 2");
    check_event(src, r.events[10], EventKind.SectionStart, "arr", "aot arr");
    check_event(src, r.events[11], EventKind.Key, "q", "aot key q");
    check_event(src, r.events[12], EventKind.Int, "3", "aot value 3");
    check_event(src, r.events[13], EventKind.SectionEnd, "", "aot close");
    check_event(src, r.events[14], EventKind.SectionStart, "arr", "second aot arr");
    check_event(src, r.events[15], EventKind.Key, "q", "second aot key q");
    check_event(src, r.events[16], EventKind.Int, "4", "second aot value 4");
    check_event(src, r.events[17], EventKind.SectionEnd, "", "eof close");

    // Dotted key with inline table and dotted key with array.
    let src2 = "w.u = { k = 1 }\nd.e = [1, 2]\n";
    let r2 = parse_toml(src2);
    eq_int(r2.err.code, 0, "dotted containers ok");
    eq_int(r2.events.len, 13, "dotted containers event count");
    check_event(src2, r2.events[0], EventKind.SectionStart, "w", "dotted inline w");
    check_event(src2, r2.events[1], EventKind.SectionStart, "u", "dotted inline u");
    check_event(src2, r2.events[2], EventKind.Key, "k", "inline key k");
    check_event(src2, r2.events[3], EventKind.Int, "1", "inline value");
    check_event(src2, r2.events[4], EventKind.SectionEnd, "", "inline end");
    check_event(src2, r2.events[5], EventKind.SectionEnd, "", "inline dotted end");
    check_event(src2, r2.events[6], EventKind.SectionStart, "d", "dotted array d");
    check_event(src2, r2.events[7], EventKind.Key, "e", "dotted array key e");
    check_event(src2, r2.events[8], EventKind.ArrayStart, "", "dotted array start");
    check_event(src2, r2.events[9], EventKind.Int, "1", "array item 1");
    check_event(src2, r2.events[10], EventKind.Int, "2", "array item 2");
    check_event(src2, r2.events[11], EventKind.ArrayEnd, "", "array end");
    check_event(src2, r2.events[12], EventKind.SectionEnd, "", "dotted array prefix end");

    // Header with quoted and dotted-quoted keys and blanks around dots.
    let src3 = "[ a . \"b c\" . 'd.e' ]\n";
    let r3 = parse_toml(src3);
    eq_int(r3.err.code, 0, "quoted header ok");
    eq_int(r3.events.len, 6, "quoted header event count");
    check_event(src3, r3.events[0], EventKind.SectionStart, "a", "header bare a");
    check_event(src3, r3.events[1], EventKind.SectionStart, "b c", "header basic key");
    ok(r3.events[1].quoted && !r3.events[1].escaped, "header basic key flags");
    check_event(src3, r3.events[2], EventKind.SectionStart, "d.e", "header literal key");
    ok(r3.events[2].quoted && !r3.events[2].escaped, "header literal key flags");
    check_event(src3, r3.events[3], EventKind.SectionEnd, "", "quoted header close 1");
    check_event(src3, r3.events[4], EventKind.SectionEnd, "", "quoted header close 2");
    check_event(src3, r3.events[5], EventKind.SectionEnd, "", "quoted header close 3");
}

fn test_arrays_and_inline_tables() {
    let src = "a = [1, 2, 3,]\nb = [\n  1, # one\n  2,\n]\nc = { x = 1, y = \"two\" }\nd = [{ a = 1 }, { a = 2 }]\ne = [[1, 2], [3]]\nf = []\ng = {}\nh = { i.j = 1 }\n";
    let r = parse_toml(src);
    eq_int(r.err.code, 0, "containers parse ok");
    // a: 6, b: 5, c: 6, d: 11, e: 10, f: 3, g: 2, h: 6 = 49 events.
    // An inline-table value emits SectionStart(name) instead of Key(name).
    eq_int(r.events.len, 49, "containers event count");
    // a (0..5)
    check_event(src, r.events[0], EventKind.Key, "a", "key a");
    check_event(src, r.events[1], EventKind.ArrayStart, "", "a start");
    check_event(src, r.events[2], EventKind.Int, "1", "a 1");
    check_event(src, r.events[3], EventKind.Int, "2", "a 2");
    check_event(src, r.events[4], EventKind.Int, "3", "a 3");
    check_event(src, r.events[5], EventKind.ArrayEnd, "", "a end");
    // b (6..10)
    check_event(src, r.events[6], EventKind.Key, "b", "key b");
    check_event(src, r.events[7], EventKind.ArrayStart, "", "b start");
    check_event(src, r.events[8], EventKind.Int, "1", "b 1");
    check_event(src, r.events[9], EventKind.Int, "2", "b 2");
    check_event(src, r.events[10], EventKind.ArrayEnd, "", "b end");
    // c (11..16)
    check_event(src, r.events[11], EventKind.SectionStart, "c", "inline c start");
    check_event(src, r.events[12], EventKind.Key, "x", "inline key x");
    check_event(src, r.events[13], EventKind.Int, "1", "inline x value");
    check_event(src, r.events[14], EventKind.Key, "y", "inline key y");
    check_event(src, r.events[15], EventKind.String, "two", "inline y value");
    check_event(src, r.events[16], EventKind.SectionEnd, "", "inline c end");
    // d (17..27)
    check_event(src, r.events[17], EventKind.Key, "d", "key d");
    check_event(src, r.events[18], EventKind.ArrayStart, "", "d start");
    check_event(src, r.events[19], EventKind.SectionStart, "", "d element 1 section");
    check_event(src, r.events[20], EventKind.Key, "a", "d element 1 key");
    check_event(src, r.events[21], EventKind.Int, "1", "d element 1 value");
    check_event(src, r.events[22], EventKind.SectionEnd, "", "d element 1 end");
    check_event(src, r.events[23], EventKind.SectionStart, "", "d element 2 section");
    check_event(src, r.events[24], EventKind.Key, "a", "d element 2 key");
    check_event(src, r.events[25], EventKind.Int, "2", "d element 2 value");
    check_event(src, r.events[26], EventKind.SectionEnd, "", "d element 2 end");
    check_event(src, r.events[27], EventKind.ArrayEnd, "", "d end");
    // e (28..37)
    check_event(src, r.events[28], EventKind.Key, "e", "key e");
    check_event(src, r.events[29], EventKind.ArrayStart, "", "e start");
    check_event(src, r.events[30], EventKind.ArrayStart, "", "e inner 1");
    check_event(src, r.events[31], EventKind.Int, "1", "e inner 1 value 1");
    check_event(src, r.events[32], EventKind.Int, "2", "e inner 1 value 2");
    check_event(src, r.events[33], EventKind.ArrayEnd, "", "e inner 1 end");
    check_event(src, r.events[34], EventKind.ArrayStart, "", "e inner 2");
    check_event(src, r.events[35], EventKind.Int, "3", "e inner 2 value");
    check_event(src, r.events[36], EventKind.ArrayEnd, "", "e inner 2 end");
    check_event(src, r.events[37], EventKind.ArrayEnd, "", "e end");
    // f (38..40)
    check_event(src, r.events[38], EventKind.Key, "f", "key f");
    check_event(src, r.events[39], EventKind.ArrayStart, "", "f start");
    check_event(src, r.events[40], EventKind.ArrayEnd, "", "f end");
    // g (41..42)
    check_event(src, r.events[41], EventKind.SectionStart, "g", "g start");
    check_event(src, r.events[42], EventKind.SectionEnd, "", "g end");
    // h (43..48)
    check_event(src, r.events[43], EventKind.SectionStart, "h", "h start");
    check_event(src, r.events[44], EventKind.SectionStart, "i", "dotted i in inline");
    check_event(src, r.events[45], EventKind.Key, "j", "dotted j in inline");
    check_event(src, r.events[46], EventKind.Int, "1", "dotted value in inline");
    check_event(src, r.events[47], EventKind.SectionEnd, "", "dotted i end");
    check_event(src, r.events[48], EventKind.SectionEnd, "", "h end");
}

fn test_strings() {
    // Basic escapes.
    let src = "s = \"a\\tb\\nc\\\"d\\\\e\\u00e9\\U0001F600\"\n";
    let r = parse_toml(src);
    eq_int(r.err.code, 0, "basic escapes ok");
    eq_int(r.events.len, 2, "basic escapes event count");
    check_event(src, r.events[1], EventKind.String, "a\\tb\\nc\\\"d\\\\e\\u00e9\\U0001F600", "basic raw span");
    ok(r.events[1].quoted && r.events[1].escaped && !r.events[1].multiline, "basic escape flags");
    let d = decoded(src, r.events[1]);
    eq_str(d, "a\tb\nc\"d\\e\xC3\xA9\xF0\x9F\x98\x80", "basic decoded");

    // Literal string: bytes kept as written.
    let src2 = "l = 'a\\nb\\t'\n";
    let r2 = parse_toml(src2);
    eq_int(r2.err.code, 0, "literal string ok");
    check_event(src2, r2.events[1], EventKind.String, "a\\nb\\t", "literal raw span");
    ok(r2.events[1].quoted && !r2.events[1].escaped && !r2.events[1].multiline, "literal flags");

    // Multiline basic: first newline is trimmed from span.
    let src3 = "m = \"\"\"\nhello\nworld\"\"\"\n";
    let r3 = parse_toml(src3);
    eq_int(r3.err.code, 0, "multiline basic ok");
    eq_int(r3.events.len, 2, "multiline basic event count");
    check_event(src3, r3.events[1], EventKind.String, "hello\nworld", "multiline basic span");
    ok(r3.events[1].quoted && r3.events[1].multiline && !r3.events[1].escaped, "multiline basic flags");
    eq_str(decoded(src3, r3.events[1]), "hello\nworld", "multiline basic decoded");

    // Multiline literal keeps backslashes.
    let src4 = "m = '''\nraw\\nline'''\n";
    let r4 = parse_toml(src4);
    eq_int(r4.err.code, 0, "multiline literal ok");
    check_event(src4, r4.events[1], EventKind.String, "raw\\nline", "multiline literal span");
    ok(r4.events[1].multiline && !r4.events[1].escaped, "multiline literal flags");

    // Line-ending backslash trims itself and the whitespace that follows.
    let src5 = "x = \"\"\"The quick brown \\\n    fox jumps\"\"\"\n";
    let r5 = parse_toml(src5);
    eq_int(r5.err.code, 0, "line-ending backslash ok");
    eq_str(decoded(src5, r5.events[1]), "The quick brown fox jumps", "line-ending backslash decoded");

    // Quotes next to the closing delimiter.
    let src6 = "q = \"\"\"\"quoted\"\"\"\"\n";
    let r6 = parse_toml(src6);
    eq_int(r6.err.code, 0, "quote run in multiline ok");
    check_event(src6, r6.events[1], EventKind.String, "\"quoted\"", "multiline keeps inner quotes");

    // Escaped quote in a single-line basic string.
    let src7 = "q = \"say \\\"hi\\\"\"\n";
    let r7 = parse_toml(src7);
    eq_int(r7.err.code, 0, "escaped quote ok");
    eq_str(decoded(src7, r7.events[1]), "say \"hi\"", "escaped quote decoded");
}

fn test_datetimes() {
    let src = "odt = 1979-05-27T07:32:00Z\nodt2 = 1979-05-27 07:32:00Z\nldt = 1979-05-27T00:32:00.999999\nld = 1979-05-27\nlt = 07:32:00\nlt2 = 00:32:00.999999\noff = 1979-05-27T00:32:00-07:00\nlower = 1979-05-27t07:32:00z\n";
    let r = parse_toml(src);
    eq_int(r.err.code, 0, "datetimes parse ok");
    eq_int(r.events.len, 16, "datetimes event count");
    check_event(src, r.events[1], EventKind.String, "1979-05-27T07:32:00Z", "offset datetime");
    ok(!r.events[1].quoted, "datetime is a bare span");
    check_event(src, r.events[3], EventKind.String, "1979-05-27 07:32:00Z", "space datetime");
    check_event(src, r.events[5], EventKind.String, "1979-05-27T00:32:00.999999", "local datetime with fraction");
    check_event(src, r.events[7], EventKind.String, "1979-05-27", "local date");
    check_event(src, r.events[9], EventKind.String, "07:32:00", "local time");
    check_event(src, r.events[11], EventKind.String, "00:32:00.999999", "local time with fraction");
    check_event(src, r.events[13], EventKind.String, "1979-05-27T00:32:00-07:00", "numeric offset");
    check_event(src, r.events[15], EventKind.String, "1979-05-27t07:32:00z", "lowercase t and z");

    check_err(parse_toml("d = 1979-13-01").err, ERR_SYNTAX, 1, 5, "bad month rejected");
    check_err(parse_toml("d = 1979-02-30").err, ERR_SYNTAX, 1, 5, "bad day rejected");
    check_err(parse_toml("d = 25:00:00").err, ERR_SYNTAX, 1, 5, "bad hour rejected");
    check_err(parse_toml("d = 07:32").err, ERR_SYNTAX, 1, 5, "short time rejected");
    check_err(parse_toml("d = 1979-05-27T07:32").err, ERR_SYNTAX, 1, 5, "date-time without seconds rejected");
}

fn test_bad_numbers() {
    check_err(parse_toml("n = 01").err, ERR_SYNTAX, 1, 5, "leading zero");
    check_err(parse_toml("n = 1_").err, ERR_SYNTAX, 1, 5, "trailing underscore");
    check_err(parse_toml("n = _1").err, ERR_SYNTAX, 1, 5, "leading underscore");
    check_err(parse_toml("n = 1__2").err, ERR_SYNTAX, 1, 5, "double underscore");
    check_err(parse_toml("n = 0x").err, ERR_SYNTAX, 1, 5, "empty hex");
    check_err(parse_toml("n = 0xG1").err, ERR_SYNTAX, 1, 5, "bad hex digit");
    check_err(parse_toml("n = 0x_1").err, ERR_SYNTAX, 1, 5, "hex leading underscore");
    check_err(parse_toml("n = +0x1").err, ERR_SYNTAX, 1, 5, "signed hex");
    check_err(parse_toml("n = 0o8").err, ERR_SYNTAX, 1, 5, "bad octal digit");
    check_err(parse_toml("n = 0b2").err, ERR_SYNTAX, 1, 5, "bad binary digit");
    check_err(parse_toml("n = 1.").err, ERR_SYNTAX, 1, 5, "float without fraction");
    check_err(parse_toml("n = .5").err, ERR_SYNTAX, 1, 5, "float without int part");
    check_err(parse_toml("n = 1e").err, ERR_SYNTAX, 1, 5, "exponent without digits");
    check_err(parse_toml("n = 1e+").err, ERR_SYNTAX, 1, 5, "signed exponent without digits");
    check_err(parse_toml("n = 03.14").err, ERR_SYNTAX, 1, 5, "float leading zero");
    check_err(parse_toml("n = 1.2.3").err, ERR_SYNTAX, 1, 5, "second dot");
    check_err(parse_toml("n = abc").err, ERR_SYNTAX, 1, 5, "text value");
    check_err(parse_toml("n = INF").err, ERR_SYNTAX, 1, 5, "uppercase inf");
    check_err(parse_toml("n = True").err, ERR_SYNTAX, 1, 5, "uppercase bool");
}

fn test_string_errors() {
    check_err(parse_toml("s = \"abc").err, ERR_UNTERMINATED_STRING, 1, 5, "unterminated basic string");
    check_err(parse_toml("s = \"a\nb\"").err, ERR_UNTERMINATED_STRING, 1, 5, "newline in basic string");
    check_err(parse_toml("s = 'abc").err, ERR_UNTERMINATED_STRING, 1, 5, "unterminated literal string");
    check_err(parse_toml("s = '''abc").err, ERR_UNTERMINATED_STRING, 1, 5, "unterminated multiline literal");
    check_err(parse_toml("s = \"\"\"abc").err, ERR_UNTERMINATED_STRING, 1, 5, "unterminated multiline basic");
    check_err(parse_toml("s = \"a\\qb\"").err, ERR_BAD_ESCAPE, 1, 7, "bad escape");
    check_err(parse_toml("s = \"a\\x41\"").err, ERR_BAD_ESCAPE, 1, 7, "\\x is not a TOML escape");
    check_err(parse_toml("s = \"a\\/\"").err, ERR_BAD_ESCAPE, 1, 7, "\\/ is not a TOML escape");
    check_err(parse_toml("s = \"a\\uD800\"").err, ERR_BAD_ESCAPE, 1, 7, "surrogate escape rejected");
    check_err(parse_toml("s = \"a\\U00110000\"").err, ERR_BAD_ESCAPE, 1, 7, "out of range code point");
    check_err(parse_toml("s = \"a\x01b\"").err, ERR_SYNTAX, 1, 7, "control character in basic string");
    check_err(parse_toml("s = 'a\x01b'").err, ERR_SYNTAX, 1, 7, "control character in literal string");
    check_err(parse_toml("s = \"\"\"a\\qb\"\"\"").err, ERR_BAD_ESCAPE, 1, 9, "bad escape in multiline basic");
    check_err(parse_toml("s = \"\"\"a\"\"\"\"\"\"").err, ERR_SYNTAX, 1, 9, "too many quotes in multiline");
    check_err(parse_toml("s = \"\xFF\"").err, ERR_INVALID_UTF8, 1, 6, "invalid UTF-8 in string");
}

fn test_structural_errors() {
    check_err(parse_toml("key").err, ERR_SYNTAX, 1, 4, "missing '='");
    check_err(parse_toml("= 1").err, ERR_SYNTAX, 1, 1, "missing key");
    check_err(parse_toml("a = 1 b = 2").err, ERR_SYNTAX, 1, 7, "missing newline after value");
    check_err(parse_toml("[a").err, ERR_UNCLOSED_SECTION, 1, 1, "unclosed table header");
    check_err(parse_toml("[]").err, ERR_EMPTY_SECTION, 1, 1, "empty table header");
    check_err(parse_toml("[a]]").err, ERR_SYNTAX, 1, 4, "extra bracket after header");
    check_err(parse_toml("[[a]").err, ERR_UNCLOSED_SECTION, 1, 1, "unclosed array-of-tables header");
    check_err(parse_toml("a = [1 2]").err, ERR_SYNTAX, 1, 8, "missing comma in array");
    check_err(parse_toml("a = [1,,2]").err, ERR_SYNTAX, 1, 8, "double comma in array");
    check_err(parse_toml("a = [1, 2").err, ERR_SYNTAX, 1, 10, "unclosed array");
    check_err(parse_toml("a = { x = 1, }").err, ERR_SYNTAX, 1, 14, "trailing comma in inline table");
    check_err(parse_toml("a = { x = 1 y = 2 }").err, ERR_SYNTAX, 1, 13, "missing comma in inline table");
    check_err(parse_toml("a = { x = 1,\n y = 2 }").err, ERR_SYNTAX, 1, 13, "newline in inline table");
    check_err(parse_toml("a = { x = 1").err, ERR_SYNTAX, 1, 12, "unclosed inline table");
    check_err(parse_toml("a = { x }").err, ERR_SYNTAX, 1, 9, "missing '=' in inline table");
    check_err(parse_toml("a = { x = }").err, ERR_SYNTAX, 1, 11, "missing value in inline table");
    check_err(parse_toml("a =").err, ERR_SYNTAX, 1, 4, "missing value at end of line");
    check_err(parse_toml("a = [1, # c").err, ERR_SYNTAX, 1, 12, "unclosed array at end of input");
}

fn test_empty_and_comments() {
    let r = parse_toml("");
    eq_int(r.err.code, 0, "empty input ok");
    eq_int(r.events.len, 0, "empty input event count");

    let r2 = parse_toml("# only a comment\n\n   # another\n");
    eq_int(r2.err.code, 0, "comment only ok");
    eq_int(r2.events.len, 0, "comment only event count");

    let src = "[s]\r\na = 1 # tail\r\nb = 2\r\n";
    let r3 = parse_toml(src);
    eq_int(r3.err.code, 0, "CRLF and inline comment ok");
    eq_int(r3.events.len, 6, "CRLF event count");
    check_event(src, r3.events[1], EventKind.Key, "a", "CRLF key a");
    check_event(src, r3.events[3], EventKind.Key, "b", "CRLF key b");

    let src4 = "a = 1";
    let r4 = parse_toml(src4);
    eq_int(r4.err.code, 0, "no final newline ok");
    eq_int(r4.events.len, 2, "no final newline event count");
}

fn test_nesting() {
    var ok64: u8[>..] = [];
    let head = "a = ";
    var q: i64 = 0;
    while q < head.len { ok64.push(head[q]); q++; }
    for k in 64 { ok64.push('['); }
    for k in 64 { ok64.push(']'); }
    let r = parse_toml(ok64);
    eq_int(r.err.code, 0, "depth 64 arrays ok");
    eq_int(r.events.len, 1 + 64 + 64, "depth 64 array event count");

    var deep: u8[>..] = [];
    q = 0;
    while q < head.len { deep.push(head[q]); q++; }
    for k in 65 { deep.push('['); }
    let r2 = parse_toml(deep);
    check_err(r2.err, ERR_NESTING, 1, 69, "65 nested arrays rejected");
    eq_int(r2.err.offset, 68, "nesting error offset");

    var deeper: u8[>..] = [];
    q = 0;
    while q < head.len { deeper.push(head[q]); q++; }
    for k in 300 { deeper.push('['); }
    let r3 = parse_toml(deeper);
    eq_int(r3.err.code, ERR_NESTING, "300 nested arrays rejected without panic");
}

fn test_fixtures() {
    let good = read_text("tests/fixtures/valid/basic.toml");
    let r = parse_toml(good);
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

    let bad_escape = read_text("tests/fixtures/invalid/bad_escape.toml");
    check_err(parse_toml(bad_escape).err, ERR_BAD_ESCAPE, 2, 7, "bad escape fixture");

    let leading_zero = read_text("tests/fixtures/invalid/leading_zero.toml");
    check_err(parse_toml(leading_zero).err, ERR_SYNTAX, 1, 5, "leading zero fixture");

    let unterminated = read_text("tests/fixtures/invalid/unterminated.toml");
    check_err(parse_toml(unterminated).err, ERR_UNTERMINATED_STRING, 1, 5, "unterminated fixture");

    let missing_eq = read_text("tests/fixtures/invalid/missing_eq.toml");
    check_err(parse_toml(missing_eq).err, ERR_SYNTAX, 1, 5, "missing '=' fixture");

    let deep = read_text("tests/fixtures/invalid/deep_nesting.toml");
    check_err(parse_toml(deep).err, ERR_NESTING, 1, 69, "deep nesting fixture");
}

fn main() {
    test_scalars();
    test_dotted_keys_and_tables();
    test_arrays_and_inline_tables();
    test_strings();
    test_datetimes();
    test_bad_numbers();
    test_string_errors();
    test_structural_errors();
    test_empty_and_comments();
    test_nesting();
    test_fixtures();

    print(passed, " passed, ", failed, " failed");
    if failed > 0 { exit(1); }
}
