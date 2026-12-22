// Phase 4 tests: unified API, format equivalence, layering and edge cases.
// Run from the repo root: goose tests/test_unified.goose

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

fn eq_flt(got: f64, want: f64, name: const u8[:]) {
    var d = got - want;
    if d < 0 { d = -d; }
    if d < 1e-6 {
        passed++;
    } else {
        failed++;
        print("FAIL: ", name, ": got ", got, ", want ", want);
    }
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

fn test_detect_format() {
    ok(detect_format("a.ini", "{}") == Format.Ini, "ini extension wins over content");
    ok(detect_format("a.INI", "{}") == Format.Ini, "ini extension is case-insensitive");
    ok(detect_format("a.json", "") == Format.Json, "json extension");
    ok(detect_format("dir/a.Json", "") == Format.Json, "json extension mixed case");
    ok(detect_format("a.toml", "") == Format.Toml, "toml extension");
    ok(detect_format("a.TOML", "") == Format.Toml, "toml extension upper case");
    ok(detect_format("", "{\"a\": 1}") == Format.Json, "sniff object is json");
    ok(detect_format("config", "[1, 2]") == Format.Json, "sniff array is json");
    ok(detect_format("", "[]") == Format.Json, "sniff empty array is json");
    ok(detect_format("", "# c\n[window]\ntitle = \"App\"\n") == Format.Toml, "sniff table header is toml");
    ok(detect_format("", "[ a . \"b\" ]\nt = 1\n") == Format.Toml, "sniff dotted header is toml");
    ok(detect_format("", "# c\n[window]\nwidth: 1280\n") == Format.Ini, "sniff colon key is ini");
    ok(detect_format("", "a = 1\n") == Format.Ini, "sniff key value is ini");
    ok(detect_format("", "true") == Format.Json, "sniff bare scalar is json");
    ok(detect_format("", "  \n") == Format.Ini, "sniff blank input is ini");
}

fn check_common(cfg: Config&, fmt: Format, name: const u8[:]) {
    ok(cfg.err.code == 0, name);
    ok(cfg.format == fmt, name);

    var out: u8[>..] = [];
    ok(get_str(cfg, "window.title", "App", out), name);
    eq_str(out, "Demo App", name);
    eq_int(get_int(cfg, "window.width", 0), 1280, name);
    eq_int(get_int(cfg, "window.height", 0), 720, name);
    ok(get_bool(cfg, "window.vsync", false), name);
    eq_flt(get_float(cfg, "audio.master_volume", 0.0), 0.8, name);

    ok(has_key(cfg, "window"), name);
    ok(has_key(cfg, "window.title"), name);
    ok(has_key(cfg, "audio.master_volume"), name);
    ok(!has_key(cfg, "window.nope"), name);

    // Missing keys return the default.
    ok(!get_str(cfg, "window.nope", "fallback", out), name);
    eq_str(out, "fallback", name);
    eq_int(get_int(cfg, "nope", -7), -7, name);
    ok(get_bool(cfg, "nope", true), name);
    eq_flt(get_float(cfg, "nope", 2.5), 2.5, name);

    // Wrong type returns the default.
    ok(!get_str(cfg, "window.width", "x", out), name);
    eq_str(out, "x", name);
    eq_int(get_int(cfg, "window.title", 9), 9, name);
    ok(get_bool(cfg, "window.width", true), name);
    eq_flt(get_float(cfg, "window.width", 1.5), 1.5, name);
}

fn test_equivalence() {
    let ini = read_text("tests/fixtures/valid/basic.ini");
    var c_ini = parse(ini, "tests/fixtures/valid/basic.ini");
    check_common(c_ini, Format.Ini, "ini fixture getters");

    let json = read_text("tests/fixtures/valid/basic.json");
    var c_json = parse(json, "tests/fixtures/valid/basic.json");
    check_common(c_json, Format.Json, "json fixture getters");

    let toml = read_text("tests/fixtures/valid/basic.toml");
    var c_toml = parse(toml, "tests/fixtures/valid/basic.toml");
    check_common(c_toml, Format.Toml, "toml fixture getters");
}

fn test_ini_values() {
    let src = "top = hello\n[n]\nneg = -5\nf = 1e3\nq = \"a\\tb\"\ns = \"1280\"\nb = true\nhex = 0x10\n";
    var cfg = parse(src, "x.ini");
    ok(cfg.err.code == 0, "ini values parse ok");
    var out: u8[>..] = [];
    ok(get_str(cfg, "top", "", out), "ini top string");
    eq_str(out, "hello", "ini top value");
    eq_int(get_int(cfg, "n.neg", 0), -5, "ini negative int");
    eq_flt(get_float(cfg, "n.f", 0.0), 1000.0, "ini exponent float");
    ok(get_bool(cfg, "n.b", false), "ini bool");
    ok(get_str(cfg, "n.q", "", out), "ini quoted string");
    eq_str(out, "a\tb", "ini quoted escapes decoded");
    ok(get_str(cfg, "n.s", "", out), "ini quoted number is string");
    eq_str(out, "1280", "ini quoted number text");
    eq_int(get_int(cfg, "n.s", 77), 77, "ini quoted number is not int");
    ok(get_str(cfg, "n.hex", "", out), "ini hex-looking value is string");
    eq_str(out, "0x10", "ini hex-looking text");
    eq_int(get_int(cfg, "n.hex", 55), 55, "ini hex-looking value is not int");
}

fn test_json_values() {
    let src = "{\"s\": \"a\\nb\\u00e9\", \"slash\": \"a\\/b\", \"i\": -0, \"f\": 1e3, \"b\": false, \"nil\": null, \"obj\": {\"k\": 4}, \"list\": [1, 2], \"n\": {\"deep\": {\"v\": 9}}}";
    var cfg = parse(src, "x.json");
    ok(cfg.err.code == 0, "json values parse ok");
    var out: u8[>..] = [];
    ok(get_str(cfg, "s", "", out), "json escaped string found");
    eq_str(out, "a\nb\xC3\xA9", "json escapes decoded");
    ok(get_str(cfg, "slash", "", out), "json slash string found");
    eq_str(out, "a/b", "json slash escape decoded");
    eq_int(get_int(cfg, "i", 9), 0, "json -0 is int zero");
    eq_flt(get_float(cfg, "f", 0.0), 1000.0, "json exponent float");
    ok(!get_bool(cfg, "b", true), "json bool false");
    ok(has_key(cfg, "nil"), "json null key exists");
    eq_int(get_int(cfg, "nil", 5), 5, "json null is not int");
    eq_int(get_int(cfg, "obj.k", 0), 4, "json nested object value");
    ok(has_key(cfg, "obj"), "json object key exists");
    ok(has_key(cfg, "list"), "json array key exists");
    eq_int(get_int(cfg, "list", 6), 6, "json array is not int");
    ok(!has_key(cfg, "list.0"), "json array indexes are not paths");
    eq_int(get_int(cfg, "n.deep.v", 0), 9, "json deep nested value");
    ok(has_key(cfg, "n.deep"), "json deep section exists");
}

fn test_toml_values() {
    let src = "[t]\nhex = 0x1F\noct = 0o17\nbin = 0b101\nunder = 1_000\nfl = 2_5.5\nneg = -42\nesc = \"a\\tb\\u00e9\"\nlit = 'c\\d'\nml = \"\"\"\nline1 \\\n    line2\"\"\"\nd = 1979-05-27\n";
    var cfg = parse(src, "x.toml");
    ok(cfg.err.code == 0, "toml values parse ok");
    eq_int(get_int(cfg, "t.hex", 0), 31, "toml hex int");
    eq_int(get_int(cfg, "t.oct", 0), 15, "toml octal int");
    eq_int(get_int(cfg, "t.bin", 0), 5, "toml binary int");
    eq_int(get_int(cfg, "t.under", 0), 1000, "toml underscored int");
    eq_flt(get_float(cfg, "t.fl", 0.0), 25.5, "toml underscored float");
    eq_int(get_int(cfg, "t.neg", 0), -42, "toml negative int");
    var out: u8[>..] = [];
    ok(get_str(cfg, "t.esc", "", out), "toml basic string found");
    eq_str(out, "a\tb\xC3\xA9", "toml basic escapes decoded");
    ok(get_str(cfg, "t.lit", "", out), "toml literal string found");
    eq_str(out, "c\\d", "toml literal keeps backslash");
    ok(get_str(cfg, "t.ml", "", out), "toml multiline string found");
    eq_str(out, "line1 line2", "toml multiline trims first newline and line-ending backslash");
    ok(get_str(cfg, "t.d", "", out), "toml datetime found");
    eq_str(out, "1979-05-27", "toml datetime raw text");

    // Dotted keys and inline tables.
    let src2 = "a.b = 2\nx = { y = 3 }\n";
    var cfg2 = parse(src2, "y.toml");
    ok(cfg2.err.code == 0, "toml dotted parse ok");
    ok(has_key(cfg2, "a"), "toml dotted prefix exists");
    eq_int(get_int(cfg2, "a.b", 0), 2, "toml dotted value");
    ok(has_key(cfg2, "x"), "toml inline table exists");
    eq_int(get_int(cfg2, "x.y", 0), 3, "toml inline table value");

    // Non-finite floats.
    let src3 = "p = inf\nm = -inf\nq = nan\n";
    var cfg3 = parse(src3, "z.toml");
    ok(cfg3.err.code == 0, "toml non-finite parse ok");
    let p = get_float(cfg3, "p", 0.0);
    let m = get_float(cfg3, "m", 0.0);
    let q = get_float(cfg3, "q", 0.0);
    ok(p > 1e300, "toml inf reads as positive infinity");
    ok(m < -1e300, "toml -inf reads as negative infinity");
    ok(q != q, "toml nan reads as nan");
}

fn test_errors_are_empty() {
    var c1 = parse("key value\n", "bad.ini");
    ok(c1.err.code != 0, "bad ini has error");
    ok(!has_key(c1, "key"), "bad ini has no keys");
    eq_int(get_int(c1, "x", 3), 3, "bad ini getter returns default");
    var out: u8[>..] = [];
    ok(!get_str(c1, "x", "d", out), "bad ini get_str returns false");
    eq_str(out, "d", "bad ini get_str returns default text");

    var c2 = parse("{", "bad.json");
    ok(c2.err.code != 0, "bad json has error");
    ok(!has_key(c2, "x"), "bad json has no keys");

    var c3 = parse("a = ", "bad.toml");
    ok(c3.err.code != 0, "bad toml has error");
    ok(!has_key(c3, "a"), "bad toml has no keys");

    var c4 = parse("[s]\nbad line\n", "pos.ini");
    ok(c4.err.code == ERR_MISSING_SEPARATOR, "ini position error code");
    ok(c4.err.line == 2 && c4.err.col == 1, "ini position line and column");
    ok(c4.err.msg.len > 0, "ini error has message");
}

fn test_layered() {
    var base = parse("{\"window\": {\"title\": \"Base\", \"width\": 800}, \"keep\": 1}", "base.json");
    var over = parse("[window]\ntitle = \"Over\"\n", "over.toml");
    ok(base.err.code == 0 && over.err.code == 0, "layer inputs parse");

    var out: u8[>..] = [];
    ok(layer_get_str(base, over, "window.title", "App", out), "layer override string found");
    eq_str(out, "Over", "layer override wins");
    eq_int(layer_get_int(base, over, "window.width", 0), 800, "layer missing override falls back to base");
    eq_int(layer_get_int(base, over, "keep", 0), 1, "layer base-only key");
    eq_int(layer_get_int(base, over, "missing", 5), 5, "layer missing key uses default");
    ok(layer_has_key(base, over, "window.title"), "layer has override key");
    ok(layer_has_key(base, over, "window.width"), "layer has base key");
    ok(!layer_has_key(base, over, "window.nope"), "layer missing key is false");

    var over3 = parse("{\"window\": {\"width\": 640, \"vsync\": true}, \"volume\": 0.5}", "over3.json");
    eq_int(layer_get_int(base, over3, "window.width", 0), 640, "layer numeric override");
    ok(layer_get_bool(base, over3, "window.vsync", false), "layer bool override");
    eq_flt(layer_get_float(base, over3, "volume", 0.0), 0.5, "layer float override");

    // An override with a parse error is ignored.
    var bad = parse("{oops", "bad.json");
    ok(layer_get_str(base, bad, "window.title", "d", out), "bad override falls back to base");
    eq_str(out, "Base", "bad override keeps base value");
    eq_int(layer_get_int(base, bad, "window.width", 0), 800, "bad override keeps base int");
}

fn test_adversarial() {
    // Empty input.
    var e_ini = parse("", "e.ini");
    eq_int(e_ini.err.code, 0, "empty ini has no error");
    ok(!has_key(e_ini, "x"), "empty ini has no keys");
    var e_json = parse("", "e.json");
    ok(e_json.err.code != 0, "empty json is an error");
    var e_toml = parse("", "e.toml");
    eq_int(e_toml.err.code, 0, "empty toml has no error");
    ok(!has_key(e_toml, "x"), "empty toml has no keys");

    // 100+ nesting levels.
    var deep_json: u8[>..] = [];
    for k in 120 { deep_json.push('['); }
    for k in 120 { deep_json.push(']'); }
    var dj = parse(deep_json, "d.json");
    ok(dj.err.code == ERR_NESTING, "deep json rejected without panic");

    var deep_toml: u8[>..] = [];
    let head = "a = ";
    var q: i64 = 0;
    while q < head.len { deep_toml.push(head[q]); q++; }
    for k in 120 { deep_toml.push('['); }
    for k in 120 { deep_toml.push(']'); }
    var dt = parse(deep_toml, "d.toml");
    ok(dt.err.code == ERR_NESTING, "deep toml rejected without panic");

    // Truncated strings.
    var t1 = parse("k = \"abc", "t.ini");
    ok(t1.err.code == ERR_UNTERMINATED_STRING, "truncated ini string");
    var t2 = parse("{\"a\": \"abc", "t.json");
    ok(t2.err.code == ERR_UNTERMINATED_STRING, "truncated json string");
    var t3 = parse("a = \"abc", "t.toml");
    ok(t3.err.code == ERR_UNTERMINATED_STRING, "truncated toml string");

    // Invalid UTF-8 in every format.
    var u1 = parse("k = \"\xFF\"", "u.ini");
    ok(u1.err.code == ERR_INVALID_UTF8, "invalid utf8 ini");
    var u2 = parse("{\"a\": \"\xFF\"}", "u.json");
    ok(u2.err.code == ERR_INVALID_UTF8, "invalid utf8 json");
    var u3 = parse("a = \"\xFF\"", "u.toml");
    ok(u3.err.code == ERR_INVALID_UTF8, "invalid utf8 toml");

    // Mixed line endings.
    var m = parse("a = 1\r\nb = 2\rc = 3\n", "m.ini");
    eq_int(m.err.code, 0, "mixed line endings ini ok");
    eq_int(get_int(m, "a", 0), 1, "mixed ini key a");
    eq_int(get_int(m, "b", 0), 2, "mixed ini key b");
    eq_int(get_int(m, "c", 0), 3, "mixed ini key c");
    var mj = parse("{\r\n\"a\": 1\r\n}", "m.json");
    eq_int(mj.err.code, 0, "crlf json ok");
    eq_int(get_int(mj, "a", 0), 1, "crlf json value");
    var mt = parse("a = 1\r\nb = 2\r\n", "m.toml");
    eq_int(mt.err.code, 0, "crlf toml ok");
    eq_int(get_int(mt, "b", 0), 2, "crlf toml value");

    // Missing final newline.
    var ni = parse("a = 1", "n.ini");
    eq_int(get_int(ni, "a", 0), 1, "ini without final newline");
    var nj = parse("{\"a\": 1}", "n.json");
    eq_int(get_int(nj, "a", 0), 1, "json without final newline");
    var nt = parse("a = 1", "n.toml");
    eq_int(get_int(nt, "a", 0), 1, "toml without final newline");

    // Sniffed format works end to end.
    var s1 = parse("{\"a\": 1}", "");
    ok(s1.format == Format.Json, "sniffed json format");
    eq_int(s1.err.code, 0, "sniffed json parses");
    eq_int(get_int(s1, "a", 0), 1, "sniffed json value");
}

fn test_fixes() {
    // A UTF-8 BOM is skipped in every format and not counted in columns.
    var b_ini = parse("\xEF\xBB\xBFa = 1\n", "bom.ini");
    eq_int(b_ini.err.code, 0, "ini bom ok");
    eq_int(get_int(b_ini, "a", 0), 1, "ini bom value");
    var b_json = parse("\xEF\xBB\xBF{\"a\": 2}", "bom.json");
    eq_int(b_json.err.code, 0, "json bom ok");
    eq_int(get_int(b_json, "a", 0), 2, "json bom value");
    var b_toml = parse("\xEF\xBB\xBFa = 3", "bom.toml");
    eq_int(b_toml.err.code, 0, "toml bom ok");
    eq_int(get_int(b_toml, "a", 0), 3, "toml bom value");
    ok(detect_format("", "\xEF\xBB\xBF{\"a\": 1}") == Format.Json, "sniff skips bom");
    ok(detect_format("", "[1]") == Format.Json, "sniff single number array is json");
    var bom_bad = parse("\xEF\xBB\xBFbad line\n", "bom_bad.ini");
    ok(bom_bad.err.code == ERR_MISSING_SEPARATOR && bom_bad.err.line == 1 && bom_bad.err.col == 1, "bom not counted in error column");

    // TOML multiline literal keeps backslashes when read; multiline basic decodes.
    var t = parse("l = '''a\\nb'''\n", "lit.toml");
    ok(t.err.code == 0, "toml multiline literal parse");
    var out: u8[>..] = [];
    ok(get_str(t, "l", "", out), "toml multiline literal found");
    eq_str(out, "a\\nb", "toml multiline literal keeps backslash");
    var t2 = parse("l = \"\"\"a\\nb\"\"\"\n", "ml.toml");
    ok(t2.err.code == 0, "toml multiline basic parse");
    ok(get_str(t2, "l", "", out), "toml multiline basic found");
    eq_str(out, "a\nb", "toml multiline basic decodes");

    // INI surrogate pair decodes; a lone surrogate is a bad escape.
    var i1 = parse("k = \"\\uD83D\\uDE00\"\n", "s.ini");
    ok(i1.err.code == 0, "ini surrogate pair accepted");
    ok(get_str(i1, "k", "", out), "ini surrogate pair found");
    eq_str(out, "\xF0\x9F\x98\x80", "ini surrogate pair decoded");
    var i2 = parse("k = \"\\uD800\"\n", "s.ini");
    ok(i2.err.code == ERR_BAD_ESCAPE, "ini lone surrogate rejected");

    // Escaped keys match the decoded dot path (a decoded dot stays one segment).
    var j1 = parse("{\"a\\u0062\": 1}", "k.json");
    ok(j1.err.code == 0, "json escaped key parse");
    eq_int(get_int(j1, "ab", 0), 1, "json escaped key matches");
    var j2 = parse("{\"x\\u002ey\": 5}", "k.json");
    eq_int(get_int(j2, "x.y", 0), 5, "json escaped dot key matches one segment");
    var t3 = parse("\"a\\u002eb\" = 7\n", "k.toml");
    ok(t3.err.code == 0, "toml escaped key parse");
    eq_int(get_int(t3, "a.b", 0), 7, "toml escaped dot key matches one segment");
}

fn main() {
    test_detect_format();
    test_equivalence();
    test_ini_values();
    test_json_values();
    test_toml_values();
    test_errors_are_empty();
    test_layered();
    test_adversarial();
    test_fixes();

    print(passed, " passed, ", failed, " failed");
    if failed > 0 { exit(1); }
}
