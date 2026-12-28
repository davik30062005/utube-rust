//! Tải yt-dlp và deno từ trang chính thức ở lần chạy đầu. Kiểm tra SHA-256 xong mới đặt vào thư mục app.
use crate::yt::app_dir;
use sha2::{Digest, Sha256};
use std::{fs, io::{self, Read, Write}, path::{Path, PathBuf}, time::Duration};

/// Tên file trong thư mục app
pub const YTDLP: &str = if cfg!(windows) { "yt-dlp.exe" } else { "yt-dlp" };
pub const DENO: &str = if cfg!(windows) { "deno.exe" } else { "deno" };

const YTDLP_URL: &str = "https://github.com/yt-dlp/yt-dlp/releases/latest/download";
const YTDLP_FILE: &str = if cfg!(windows) { "yt-dlp.exe" } else { "yt-dlp_macos" }; // tên trên trang phát hành
const DENO_URL: &str = "https://github.com/denoland/deno/releases/latest/download";
const DENO_ZIP: &str = if cfg!(windows) { "deno-x86_64-pc-windows-msvc.zip" } else if cfg!(target_arch = "aarch64") { "deno-aarch64-apple-darwin.zip" } else { "deno-x86_64-apple-darwin.zip" };

/// Thiếu yt-dlp hoặc deno trong thư mục app
pub fn missing() -> bool {
    let d = app_dir();
    !d.join(YTDLP).exists() || !d.join(DENO).exists()
}

/// Tải những tệp còn thiếu. Chạy blocking, gọi từ luồng nền.
pub fn install(progress: impl Fn(String)) -> Result<(), String> {
    let dir = app_dir();
    let agent = ureq::AgentBuilder::new().timeout_connect(Duration::from_secs(15)).timeout_read(Duration::from_secs(30)).build();
    if !dir.join(YTDLP).exists() {
        let part = fetch(&agent, &format!("{YTDLP_URL}/{YTDLP_FILE}"), &format!("{YTDLP_URL}/SHA2-256SUMS"), YTDLP_FILE, &dir, "yt-dlp", &progress)?;
        place(&part, &dir.join(YTDLP))?;
    }
    if !dir.join(DENO).exists() {
        let zip = fetch(&agent, &format!("{DENO_URL}/{DENO_ZIP}"), &format!("{DENO_URL}/{DENO_ZIP}.sha256sum"), DENO_ZIP, &dir, "deno", &progress)?;
        let r = extract_deno(&zip, &dir, &progress);
        let _ = fs::remove_file(&zip);
        r?;
    }
    Ok(())
}

/// Tải `url` vào `dir` rồi so SHA-256 với mã trong `sums_url`. Trả về tệp tạm đã khớp mã.
pub(crate) fn fetch(agent: &ureq::Agent, url: &str, sums_url: &str, file: &str, dir: &Path, name: &str, progress: &dyn Fn(String)) -> Result<PathBuf, String> {
    let sums = text(agent, sums_url).map_err(|e| format!("Không tải được mã kiểm tra của {name}: {e}"))?;
    let want = sum_for(&sums, file).ok_or_else(|| format!("Không tìm thấy mã SHA-256 của {name}"))?;
    let part = dir.join(format!("{file}.part"));
    let got = download(agent, url, &part, name, progress)?;
    if !got.eq_ignore_ascii_case(&want) {
        let _ = fs::remove_file(&part);
        return Err(format!("Sai mã SHA-256 của {name}, đã hủy tệp tải về."));
    }
    Ok(part)
}

fn text(agent: &ureq::Agent, url: &str) -> Result<String, String> {
    agent.get(url).call().map_err(|e| e.to_string())?.into_string().map_err(|e| e.to_string())
}

/// Tải về `part` và băm SHA-256 trong lúc tải. Lỗi thì xóa tệp dở.
fn download(agent: &ureq::Agent, url: &str, part: &Path, name: &str, progress: &dyn Fn(String)) -> Result<String, String> {
    let r = stream(agent, url, part, name, progress);
    if r.is_err() { let _ = fs::remove_file(part); }
    r
}

fn stream(agent: &ureq::Agent, url: &str, part: &Path, name: &str, progress: &dyn Fn(String)) -> Result<String, String> {
    let r = agent.get(url).call().map_err(|e| format!("Không tải được {name}: {e}"))?;
    let total: u64 = r.header("Content-Length").and_then(|v| v.parse().ok()).unwrap_or(0);
    let mut src = r.into_reader();
    let mut out = fs::File::create(part).map_err(|e| format!("Không ghi được {name}: {e}"))?;
    let (mut h, mut buf, mut done, mut last) = (Sha256::new(), vec![0u8; 1 << 16], 0u64, u64::MAX);
    loop {
        let n = src.read(&mut buf).map_err(|e| format!("Tải {name} bị gián đoạn: {e}"))?;
        if n == 0 { break }
        h.update(&buf[..n]);
        out.write_all(&buf[..n]).map_err(|e| format!("Ghi {name} thất bại: {e}"))?;
        done += n as u64;
        let pct = done * 100 / total.max(1);
        if total > 0 && pct != last { last = pct; progress(format!("Đang tải {name}… {pct}%")) }
    }
    Ok(h.finalize().iter().map(|b| format!("{b:02x}")).collect())
}

/// Mã SHA-256 của `file` trong nội dung file checksum: dạng "<hash>  ten-file" (SHA2-256SUMS, .sha256sum)
/// hoặc dòng "Hash : <hash>" kiểu PowerShell. Không có hoặc các dòng mâu thuẫn thì trả về None.
pub(crate) fn sum_for(text: &str, file: &str) -> Option<String> {
    let mut v: Vec<String> = text.lines().filter_map(|l| {
        let l = l.trim();
        let hash = match l.split_once(':') {
            Some((k, v)) if k.trim() == "Hash" => v.trim(),
            _ => {
                let (h, f) = l.split_once(char::is_whitespace)?;
                if f.trim().trim_start_matches('*') != file { return None }
                h
            }
        };
        let hash = hash.to_ascii_lowercase();
        (hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit())).then_some(hash)
    }).collect();
    v.sort();
    v.dedup();
    if v.len() == 1 { v.pop() } else { None }
}

fn place(part: &Path, dest: &Path) -> Result<(), String> {
    #[cfg(unix)]
    { use std::os::unix::fs::PermissionsExt; fs::set_permissions(part, fs::Permissions::from_mode(0o755)).map_err(|e| e.to_string())?; }
    fs::rename(part, dest).map_err(|e| { let _ = fs::remove_file(part); format!("Không lưu được {}: {e}", dest.display()) })
}

/// Lấy deno ra khỏi gói zip đã kiểm tra mã
fn extract_deno(zip: &Path, dir: &Path, progress: &dyn Fn(String)) -> Result<(), String> {
    progress("Đang giải nén deno…".into());
    let part = dir.join(format!("{DENO}.part"));
    let r = (|| -> Result<(), String> {
        let mut ar = zip::ZipArchive::new(fs::File::open(zip).map_err(|e| e.to_string())?).map_err(|e| format!("Gói deno lỗi: {e}"))?;
        let mut src = ar.by_name(DENO).map_err(|e| format!("Không thấy {DENO} trong gói: {e}"))?;
        io::copy(&mut src, &mut fs::File::create(&part).map_err(|e| e.to_string())?).map_err(|e| format!("Giải nén deno lỗi: {e}"))?;
        Ok(())
    })();
    if r.is_err() { let _ = fs::remove_file(&part); return r }
    place(&part, &dir.join(DENO))
}

#[cfg(test)]
mod tests {
    use super::sum_for;

    #[test]
    fn ytdlp_sums() {
        let (a, b, c) = ("a".repeat(64), "b".repeat(64), "c".repeat(64));
        let t = format!("{a}  yt-dlp_linux\n{b}  yt-dlp.exe\n{c}  yt-dlp.exe.zip\n");
        assert_eq!(sum_for(&t, "yt-dlp.exe"), Some(b.clone()));
        assert_eq!(sum_for(&format!("{b} *yt-dlp.exe\n"), "yt-dlp.exe"), Some(b));
        assert_eq!(sum_for(&t, "yt-dlp_macos"), None);
    }

    #[test]
    fn deno_sums() {
        let (h, lower) = ("AB".repeat(32), "ab".repeat(32));
        let t = format!("Algorithm : SHA256\nPath      : C:\\x\\deno-x86_64-pc-windows-msvc.zip\nHash      : {h}\n\n{lower} *deno-x86_64-pc-windows-msvc.zip\n");
        assert_eq!(sum_for(&t, "deno-x86_64-pc-windows-msvc.zip"), Some(lower.clone()));
        assert_eq!(sum_for(&format!("Hash      : {h}\n"), "deno-x86_64-pc-windows-msvc.zip"), Some(lower));
    }

    #[test]
    fn bad_sums() {
        assert_eq!(sum_for(&format!("{}  yt-dlp.exe\n", "a".repeat(63)), "yt-dlp.exe"), None);
        assert_eq!(sum_for(&format!("{}  yt-dlp.exe\n{}  yt-dlp.exe\n", "a".repeat(64), "b".repeat(64)), "yt-dlp.exe"), None);
        assert_eq!(sum_for("", "yt-dlp.exe"), None);
    }
}
