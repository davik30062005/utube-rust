#[path = "src/logo.rs"]
mod logo;
use image::{codecs::ico::{IcoEncoder, IcoFrame}, ExtendedColorType::Rgba8};

fn main() {
    let cfg = slint_build::CompilerConfiguration::new().with_style("fluent-dark".into());
    slint_build::compile_with_config("ui/app.slint", cfg).unwrap();

    println!("cargo:rerun-if-changed=src/logo.rs");
    let out = std::path::PathBuf::from(std::env::var("OUT_DIR").unwrap());
    match std::env::var("CARGO_CFG_TARGET_OS").as_deref() { Ok("windows") => windows(&out), Ok("macos") => macos(&out), _ => {} }
}

fn windows(out: &std::path::Path) {
    let frames: Vec<_> = [16, 24, 32, 48, 64, 128, 256].iter().map(|&s| IcoFrame::as_png(&logo::render(s), s, s, Rgba8).unwrap()).collect();
    let ico = out.join("app.ico");
    IcoEncoder::new(std::fs::File::create(&ico).unwrap()).encode_images(&frames).unwrap();
    // Windows bản N không có Media Foundation: chỉ nạp khi xem hình, để app vẫn mở được
    println!("cargo:rustc-link-arg-bins=/DELAYLOAD:mfplat.dll");
    println!("cargo:rustc-link-lib=delayimp");
    winresource::WindowsResource::new().set_icon(ico.to_str().unwrap()).set("ProductName", "UTube Rust").set("FileDescription", "UTube Rust").compile().unwrap();
}

/// Biểu tượng .icns cho gói .app (installer/mac.sh lấy ở đây). Kiểu macOS chừa lề quanh hình.
fn macos(out: &std::path::Path) {
    let mut body = vec![];
    for (kind, size) in [(b"ic11", 32), (b"ic12", 64), (b"ic07", 128), (b"ic13", 256), (b"ic14", 512), (b"ic10", 1024u32)] {
        let inner = size * 824 / 1024;
        let mut img = image::RgbaImage::new(size, size);
        let at = ((size - inner) / 2) as i64;
        image::imageops::replace(&mut img, &image::RgbaImage::from_raw(inner, inner, logo::render(inner)).unwrap(), at, at);
        let mut png = std::io::Cursor::new(vec![]);
        img.write_to(&mut png, image::ImageFormat::Png).unwrap();
        let png = png.into_inner();
        body.extend_from_slice(kind);
        body.extend((png.len() as u32 + 8).to_be_bytes());
        body.extend(png);
    }
    let head = [&b"icns"[..], &(body.len() as u32 + 8).to_be_bytes()].concat();
    std::fs::write(out.join("app.icns"), [head, body].concat()).unwrap();
}
