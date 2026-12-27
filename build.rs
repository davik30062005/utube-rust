#[path = "src/logo.rs"]
mod logo;
use image::{codecs::ico::{IcoEncoder, IcoFrame}, ExtendedColorType::Rgba8};

fn main() {
    let cfg = slint_build::CompilerConfiguration::new().with_style("fluent-dark".into());
    slint_build::compile_with_config("ui/app.slint", cfg).unwrap();

    println!("cargo:rerun-if-changed=src/logo.rs");
    let out = std::path::PathBuf::from(std::env::var("OUT_DIR").unwrap());
    let frames: Vec<_> = [16, 24, 32, 48, 64, 128, 256].iter().map(|&s| IcoFrame::as_png(&logo::render(s), s, s, Rgba8).unwrap()).collect();
    let ico = out.join("app.ico");
    IcoEncoder::new(std::fs::File::create(&ico).unwrap()).encode_images(&frames).unwrap();
    // Windows bản N không có Media Foundation: chỉ nạp khi xem hình, để app vẫn mở được
    println!("cargo:rustc-link-arg-bins=/DELAYLOAD:mfplat.dll");
    println!("cargo:rustc-link-lib=delayimp");
    winresource::WindowsResource::new().set_icon(ico.to_str().unwrap()).set("ProductName", "UTube Rust").set("FileDescription", "UTube Rust").compile().unwrap();
}
