// goosefig example: load a config file and read typed values with defaults.
// Run from the repo root:
//   goose examples/load_config.goose

import std;
import os;
import goosefig from "../src";

fn main() {
    let path = "tests/fixtures/valid/basic.toml";

    var raw: u8[>..] = [];
    if !read_file(path, raw) {
        print("cannot read ", path);
        exit(1);
    }

    var cfg = parse(raw, path);
    if cfg.err.code != 0 {
        print("error: ", cfg.err);
        exit(1);
    }

    var scratch: u8[>..] = [];
    get_str(cfg, "window.title", "App", scratch);
    let title = scratch;
    let width = get_int(cfg, "window.width", 1280);
    let height = get_int(cfg, "window.height", 720);
    let vsync = get_bool(cfg, "window.vsync", true);
    let volume = get_float(cfg, "audio.master_volume", 0.8);

    print("title  = ", title);
    print("width  = ", width);
    print("height = ", height);
    print("vsync  = ", vsync);
    print("volume = ", volume);
}
