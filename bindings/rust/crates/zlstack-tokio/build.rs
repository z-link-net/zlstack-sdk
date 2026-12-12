use std::env;
use std::path::PathBuf;

fn main() {
    let mut search_paths = Vec::new();

    if let Ok(dir) = env::var("ZLSTACK_LIB_DIR") {
        search_paths.push(PathBuf::from(dir));
    }

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap_or_default());
    // zlstack-sdk output directory
    search_paths.push(manifest_dir.join("../../../../zig-out/lib"));
    // zlstack output directory
    search_paths.push(manifest_dir.join("../../../../../zlstack/zig-out/lib"));
    search_paths.push(manifest_dir.join("../../../../../zig-out/lib"));

    let mut found = false;
    for path in &search_paths {
        if path.join("libzlstack_sdk.so").exists() || path.join("libzlstack.so").exists() {
            let p_str = path.to_string_lossy();
            println!("cargo:rustc-link-search=native={}", p_str);
            println!("cargo:rustc-link-arg=-Wl,-rpath,{}", p_str);
            found = true;
            break;
        }
    }

    if !found {
        let fallback = manifest_dir.join("../../../../zig-out/lib");
        let p_str = fallback.to_string_lossy();
        println!("cargo:rustc-link-search=native={}", p_str);
        println!("cargo:rustc-link-arg=-Wl,-rpath,{}", p_str);
    }

    println!("cargo:rustc-link-lib=dylib=zlstack_sdk");
}
