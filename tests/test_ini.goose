// Phase 1 tests: core helpers and the INI frontend.
// Run from the repo root: goose tests/test_ini.goose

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

fn test_basic_and_positions() {
    let src = "a=1\r\nb=2\rc=3\nd bad";
    let r = parse_ini(src);
    check_err(r.err, ERR_MISSING_SEPARATOR, 4, 1, "mixed line endings position");

    let r2 = parse_ini("\n\n  bad line");
    check_err(r2.err, ERR_MISSING_SEPARATOR, 3, 3, "error column after blanks");

    let r3 = parse_ini("[s]\r\nk = \"x\\q\"");
    check_err(r3.err, ERR_BAD_ESCAPE, 2, 7, "bad escape position");
}

fn test_empty_and_blank() {
    let r = parse_ini("");
    check_err(r.err, ERR_NONE, 0, 0, "empty input has no error");
    eq_int(r.events.len, 0, "empty input has no events");

    let src = "\n\n   \n# only a comment\n; another\n";
    let r2 = parse_ini(src);
    eq_int(r2.err.code, 0, "comment only is valid");
    eq_int(r2.events.len, 0, "comment only has no events");
}

fn test_sections_and_keys() {
    let src = "# head\n[window]\ntitle = App\nwidth: 1280\n\n[audio]\nvolume = 0.8\nvsync = true\n";
    let r = parse_ini(src);
    eq_int(r.err.code, 0, "basic parse ok");
    eq_int(r.events.len, 12, "basic event count");
    check_event(src, r.events[0], EventKind.SectionStart, "window", "section start");
    check_event(src, r.events[1], EventKind.Key, "title", "key title");
    check_event(src, r.events[2], EventKind.String, "App", "value App");
    check_event(src, r.events[3], EventKind.Key, "width", "key width");
    check_event(src, r.events[4], EventKind.Int, "1280", "value 1280");
    check_event(src, r.events[5], EventKind.SectionEnd, "", "section end before next");
    check_event(src, r.events[6], EventKind.SectionStart, "audio", "section start audio");
    check_event(src, r.events[7], EventKind.Key, "volume", "key volume");
    check_event(src, r.events[8], EventKind.Float, "0.8", "value 0.8");
    check_event(src, r.events[9], EventKind.Key, "vsync", "key vsync");
    check_event(src, r.events[10], EventKind.Bool, "true", "value true");
    check_event(src, r.events[11], EventKind.SectionEnd, "", "section end at eof");

    // keys and section names are trimmed, no final newline is fine
    let src2 = "  [ pad ]  \n  spaced key   =   spaced value   ";
    let r2 = parse_ini(src2);
    eq_int(r2.err.code, 0, "trimmed parse ok");
    eq_int(r2.events.len, 4, "trimmed event count");
    check_event(src2, r2.events[0], EventKind.SectionStart, "pad", "trimmed section name");
    check_event(src2, r2.events[1], EventKind.Key, "spaced key", "trimmed key");
    check_event(src2, r2.events[2], EventKind.String, "spaced value", "trimmed value");
    check_event(src2, r2.events[3], EventKind.SectionEnd, "", "trimmed section end");
}

fn test_classification() {
    let src = "a = true\nb = false\nc = -5\nd = +12\ne = 3.5\nf = 1e3\ng = 0x10\nh = hello world\ni =\nj = 007\n";
    let r = parse_ini(src);
    eq_int(r.err.code, 0, "classify parse ok");
    eq_int(r.events.len, 20, "classify event count");
    check_event(src, r.events[1], EventKind.Bool, "true", "true is bool");
    check_event(src, r.events[3], EventKind.Bool, "false", "false is bool");
    check_event(src, r.events[5], EventKind.Int, "-5", "negative int");
    check_event(src, r.events[7], EventKind.Int, "+12", "plus int");
    check_event(src, r.events[9], EventKind.Float, "3.5", "float");
    check_event(src, r.events[11], EventKind.Float, "1e3", "exponent float");
    check_event(src, r.events[13], EventKind.String, "0x10", "hex-looking is string");
    check_event(src, r.events[15], EventKind.String, "hello world", "bare text");
    check_event(src, r.events[17], EventKind.String, "", "empty value");
    check_event(src, r.events[19], EventKind.Int, "007", "leading zeros stay int");
}

fn test_comments() {
    let src = "a = 1 ; tail comment\nb = text # note\nc = \"x#y\" ; note\nd = ; empty\ne = abc#def\n[t] ; section comment\nf = 'a ; b'\n";
    let r = parse_ini(src);
    eq_int(r.err.code, 0, "comments parse ok");
    eq_int(r.events.len, 14, "comments event count");
    check_event(src, r.events[1], EventKind.Int, "1", "int before inline comment");
    check_event(src, r.events[3], EventKind.String, "text", "text before inline comment");
    check_event(src, r.events[5], EventKind.String, "x#y", "hash inside quotes kept");
    ok(r.events[5].quoted, "quoted flag set");
    check_event(src, r.events[7], EventKind.String, "", "value is only a comment");
    check_event(src, r.events[9], EventKind.String, "abc#def", "hash without blank kept");
    check_event(src, r.events[10], EventKind.SectionStart, "t", "section with comment");
    check_event(src, r.events[12], EventKind.String, "a ; b", "single quoted keeps semicolon");
    ok(r.events[12].quoted && !r.events[12].escaped, "single quoted is literal");
    check_event(src, r.events[13], EventKind.SectionEnd, "", "final section end");
}

fn test_quoted_and_escapes() {
    let src = "q = \"hello world\"\nlit = 'a\\nb'\nempty = \"\"\nesc = \"a\\tb\\nc\\\\d\\\"e\\x41\\u00e9\"\n";
    let r = parse_ini(src);
    eq_int(r.err.code, 0, "quoted parse ok");
    eq_int(r.events.len, 8, "quoted event count");
    check_event(src, r.events[1], EventKind.String, "hello world", "double quoted raw");
    ok(r.events[1].quoted && r.events[1].escaped, "double quoted flags");
    check_event(src, r.events[3], EventKind.String, "a\\nb", "literal backslash kept");
    ok(r.events[3].quoted && !r.events[3].escaped, "literal quote flags");
    check_event(src, r.events[5], EventKind.String, "", "empty quoted");
    check_event(src, r.events[7], EventKind.String, "a\\tb\\nc\\\\d\\\"e\\x41\\u00e9", "escaped raw kept");
    var dec: u8[>..] = [];
    let bad = decode_escapes(span_bytes(src, r.events[7].span), dec);
    eq_int(bad, -1, "decode succeeds");
    eq_str(dec, "a\tb\nc\\d\"eAé", "escape decoding");
}

fn test_decode_escapes() {
    var out: u8[>..] = [];
    let raw = """a\tb\nc\\d\"e\'f\x41\u00e9\U0001F600""";
    eq_int(decode_escapes(raw, out), -1, "decode full escape set ok");
    eq_str(out, "a\tb\nc\\d\"e'fAé\xF0\x9F\x98\x80", "decoded bytes");
    out.clear();
    eq_int(decode_escapes("""\0""", out), -1, "decode NUL ok");
    eq_int(out.len, 1, "NUL is one byte");
    ok(out[0] == 0, "NUL byte value");
    out.clear();
    eq_int(decode_escapes("""\b\f""", out), -1, "decode bs ff ok");
    eq_int(out.len, 2, "bs ff length");
    ok(out[0] == 8 && out[1] == 12, "bs ff values");
    out.clear();
    eq_int(decode_escapes("""\q""", out), 0, "unknown escape rejected");
    eq_int(decode_escapes("""ab\x4""", out), 2, "short hex escape rejected");
    eq_int(decode_escapes("""\u12""", out), 0, "short unicode escape rejected");
    eq_int(decode_escapes("""\uD800""", out), 0, "surrogate escape rejected");
    eq_int(decode_escapes("""\U00110000""", out), 0, "code point out of range rejected");
    eq_int(decode_escapes("""trailing\""", out), 8, "trailing backslash rejected");
}

fn test_malformed() {
    let r1 = parse_ini("key value\n");
    check_err(r1.err, ERR_MISSING_SEPARATOR, 1, 1, "missing separator");

    let r2 = parse_ini("= value\n");
    check_err(r2.err, ERR_EMPTY_KEY, 1, 1, "empty key before =");

    let r3 = parse_ini("  : value\n");
    check_err(r3.err, ERR_EMPTY_KEY, 1, 3, "empty key before :");

    let r4 = parse_ini("[sec\n");
    check_err(r4.err, ERR_UNCLOSED_SECTION, 1, 1, "unclosed section");

    let r5 = parse_ini("[]\n");
    check_err(r5.err, ERR_EMPTY_SECTION, 1, 1, "empty section name");

    let r6 = parse_ini("[a] junk\n");
    check_err(r6.err, ERR_SYNTAX, 1, 5, "text after section header");

    let r7 = parse_ini("k = \"abc\n");
    check_err(r7.err, ERR_UNTERMINATED_STRING, 1, 5, "unterminated double quote");

    let r8 = parse_ini("k = 'abc\n");
    check_err(r8.err, ERR_UNTERMINATED_STRING, 1, 5, "unterminated single quote");

    let r9 = parse_ini("k = \"abc\\\n");
    check_err(r9.err, ERR_UNTERMINATED_STRING, 1, 5, "trailing backslash in quote");

    let r10 = parse_ini("k = \"a\\qb\"\n");
    check_err(r10.err, ERR_BAD_ESCAPE, 1, 7, "bad escape \\q");

    let r11 = parse_ini("k = \"a\\x4\"\n");
    check_err(r11.err, ERR_BAD_ESCAPE, 1, 7, "short \\x escape");

    let r12 = parse_ini("k = \"a\\u12\"\n");
    check_err(r12.err, ERR_BAD_ESCAPE, 1, 7, "short \\u escape");

    let r13 = parse_ini("k = \"ok\" junk\n");
    check_err(r13.err, ERR_SYNTAX, 1, 10, "text after closing quote");

    let r14 = parse_ini("k = \"ok\" # fine\n");
    eq_int(r14.err.code, 0, "comment after closing quote ok");

    let r15 = parse_ini("a = \xFF\n");
    check_err(r15.err, ERR_INVALID_UTF8, 1, 5, "invalid UTF-8 reported with position");
    ok(r15.err.msg.len > 0, "error message is set");
}

fn test_utf8() {
    eq_int(utf8_error_at("plain ascii"), -1, "ascii is valid");
    eq_int(utf8_error_at("héllo"), -1, "2-byte utf8 is valid");
    eq_int(utf8_error_at("é€😀"), -1, "2, 3 and 4 byte utf8 valid");
    eq_int(utf8_error_at("\xC3\x28"), 0, "bad continuation rejected");
    eq_int(utf8_error_at("a\xC0\xAF"), 1, "overlong 2-byte rejected");
    eq_int(utf8_error_at("\xED\xA0\x80"), 0, "surrogate rejected");
    eq_int(utf8_error_at("\xE2\x82"), 0, "truncated 3-byte rejected");
    eq_int(utf8_error_at("\xF4\x90\x80\x80"), 0, "above U+10FFFF rejected");
    eq_int(utf8_error_at("\xF0\x9F\x98"), 0, "truncated 4-byte rejected");
    eq_int(utf8_error_at("\x80"), 0, "lone continuation rejected");
    ok(utf8_valid("ok é"), "utf8_valid true");
    ok(!utf8_valid("\x80"), "utf8_valid false");
}

fn test_line_col() {
    // LF, CR and CRLF all break lines
    let src = "ab\ncd\ref\r\ngh";
    let p0 = line_col_at(src, 0);
    ok(p0.line == 1 && p0.col == 1, "position at start");
    let p1 = line_col_at(src, 2);
    ok(p1.line == 1 && p1.col == 3, "position at LF");
    let p2 = line_col_at(src, 3);
    ok(p2.line == 2 && p2.col == 1, "position after LF");
    let p5 = line_col_at(src, 6);
    ok(p5.line == 3 && p5.col == 1, "position after CR");
    let p6 = line_col_at(src, 9);
    ok(p6.line == 4 && p6.col == 1, "position after CRLF");
    let p7 = line_col_at(src, 10);
    ok(p7.line == 4 && p7.col == 1, "position on first byte of last line");
    let p7b = line_col_at(src, 11);
    ok(p7b.line == 4 && p7b.col == 2, "position on last line");
    let p8 = line_col_at(src, 999);
    ok(p8.line == 4 && p8.col == 3, "position past end clamps");
}

fn test_dot_paths() {
    ok(dot_path_match("window", "width", "window.width"), "section.key matches");
    ok(dot_path_match("", "width", "width"), "top-level key matches");
    ok(!dot_path_match("window", "width", "window.wid"), "prefix of key fails");
    ok(!dot_path_match("window", "width", "windowx.width"), "longer prefix fails");
    ok(!dot_path_match("window", "width", "a.window.width"), "extra leading segment fails");
    ok(dot_path_match("", "", ""), "empty matches empty");
    let path = "window.ui.width";
    let head = path_head(path);
    eq_str(span_bytes(path, head), "window", "path head");
    eq_str(path_tail(path), "ui.width", "path tail");
    eq_str(path_tail("width"), "", "path tail of one segment");
}

fn test_span_and_error_format() {
    let src = "hello";
    let mid = Span { start: 1, len: 3 };
    eq_str(span_bytes(src, mid), "ell", "span bytes");
    eq_str(span_bytes(src, Span { start: 99, len: 4 }), "", "span past end is empty");
    eq_str(span_bytes(src, Span { start: 3, len: 99 }), "lo", "span clamps length");

    let e = make_error("line one\nbad here", ERR_SYNTAX, 9, "boom");
    ok(e.code == ERR_SYNTAX && e.line == 2 && e.col == 1 && e.offset == 9, "make_error position");
    eq_str(str(e), "2:1: boom (code 2)", "error text");
}

fn test_fixtures() {
    let good = read_text("tests/fixtures/valid/basic.ini");
    let r = parse_ini(good);
    eq_int(r.err.code, 0, "valid fixture parses");
    eq_int(r.events.len, 14, "valid fixture event count");
    check_event(good, r.events[0], EventKind.SectionStart, "window", "fixture section window");
    check_event(good, r.events[2], EventKind.String, "Demo App", "fixture title");
    check_event(good, r.events[4], EventKind.Int, "1280", "fixture width");
    check_event(good, r.events[6], EventKind.Int, "720", "fixture height");
    check_event(good, r.events[8], EventKind.Bool, "true", "fixture vsync");
    check_event(good, r.events[10], EventKind.SectionStart, "audio", "fixture section audio");
    check_event(good, r.events[12], EventKind.Float, "0.8", "fixture volume");
    check_event(good, r.events[13], EventKind.SectionEnd, "", "fixture final section end");

    let bad_escape = read_text("tests/fixtures/invalid/bad_escape.ini");
    let rb = parse_ini(bad_escape);
    check_err(rb.err, ERR_BAD_ESCAPE, 1, 12, "bad escape fixture");

    let unclosed = read_text("tests/fixtures/invalid/unclosed_section.ini");
    let ru = parse_ini(unclosed);
    check_err(ru.err, ERR_UNCLOSED_SECTION, 1, 1, "unclosed section fixture");

    let missing = read_text("tests/fixtures/invalid/missing_separator.ini");
    let rm = parse_ini(missing);
    check_err(rm.err, ERR_MISSING_SEPARATOR, 2, 1, "missing separator fixture");
}

fn main() {
    test_basic_and_positions();
    test_empty_and_blank();
    test_sections_and_keys();
    test_classification();
    test_comments();
    test_quoted_and_escapes();
    test_decode_escapes();
    test_malformed();
    test_utf8();
    test_line_col();
    test_dot_paths();
    test_span_and_error_format();
    test_fixtures();

    print(passed, " passed, ", failed, " failed");
    if failed > 0 { exit(1); }
}
