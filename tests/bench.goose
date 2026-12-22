// Micro-benchmarks for the hot paths: parse (all formats) and getters.
// Run from the repo root: goose tests/bench.goose
// Numbers are ns per operation on this machine. Use them for relative
// comparison before and after a change, not as absolute targets.

import std;
import os;
import goosefig from "../src";

fn bench_parse(label: const u8[:], src: const u8[:], hint: const u8[:], iters: i64) {
    var acc: i64 = 0;
    let t0 = clock_ns();
    var i: i64 = 0;
    while i < iters {
        let c = parse(src, hint);
        acc += c.events.len;
        i++;
    }
    let dt = clock_ns() - t0;
    if acc < 0 { print("x"); }
    print(label, ": ", dt / iters, " ns/op, ", src.len, " bytes");
}

fn build_json() -> u8[>..] {
    var s: u8[>..] = [];
    format(s, "{");
    for sec in 40 {
        if sec > 0 { format(s, ", "); }
        format(s, "\"s", sec, "\": {");
        for k in 50 {
            if k > 0 { format(s, ", "); }
            format(s, "\"k", k, "\": \"value ", sec, "-", k, "\"");
        }
        format(s, "}");
    }
    format(s, "}");
    return s;
}

fn build_ini() -> u8[>..] {
    var s: u8[>..] = [];
    for sec in 40 {
        format(s, "[s", sec, "]\n");
        for k in 50 {
            format(s, "k", k, " = value ", sec, "-", k, "\n");
        }
    }
    return s;
}

fn build_toml() -> u8[>..] {
    var s: u8[>..] = [];
    for sec in 40 {
        format(s, "[s", sec, "]\n");
        for k in 50 {
            format(s, "k", k, " = \"value ", sec, "-", k, "\"\n");
        }
    }
    return s;
}

fn bench_gets(label: const u8[:], src: const u8[:], hint: const u8[:], path: const u8[:], iters: i64) {
    var cfg = parse(src, hint);
    let t0 = clock_ns();
    var acc: i64 = 0;
    var i: i64 = 0;
    while i < iters {
        acc += get_int(cfg, path, 0);
        i++;
    }
    let dt = clock_ns() - t0;
    if acc < 0 { print("x"); }
    print(label, ": ", dt * 1000 / iters, " ps/op (get_int ", path, ")");
}

fn main() {
    let f_ini = "tests/fixtures/valid/basic.ini";
    let f_json = "tests/fixtures/valid/basic.json";
    let f_toml = "tests/fixtures/valid/basic.toml";

    var b_ini: u8[>..] = [];
    var b_json: u8[>..] = [];
    var b_toml: u8[>..] = [];
    read_file(f_ini, b_ini);
    read_file(f_json, b_json);
    read_file(f_toml, b_toml);

    bench_parse("small ini ", b_ini, f_ini, 2000);
    bench_parse("small json", b_json, f_json, 2000);
    bench_parse("small toml", b_toml, f_toml, 2000);

    let big_ini = build_ini();
    let big_json = build_json();
    let big_toml = build_toml();
    bench_parse("big ini   ", big_ini, "big.ini", 100);
    bench_parse("big json  ", big_json, "big.json", 100);
    bench_parse("big toml  ", big_toml, "big.toml", 100);

    bench_gets("get json  ", big_json, "big.json", "s10.k10", 2000);
    bench_gets("get ini   ", big_ini, "big.ini", "s10.k10", 2000);
    bench_gets("get toml  ", big_toml, "big.toml", "s10.k10", 2000);
}
