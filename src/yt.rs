//! Hỏi YouTube qua yt-dlp. Nó chỉ chạy vài giây mỗi lần rồi thoát.
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{collections::BTreeMap, io::{BufRead, BufReader, Read}, os::windows::process::CommandExt, path::PathBuf, process::{Command, Stdio}, sync::{atomic::{AtomicU32, Ordering}, Arc, Mutex}, time::{Duration, SystemTime, UNIX_EPOCH}};

#[derive(Clone, Serialize, Deserialize, PartialEq, Debug)]
pub struct Track { pub id: String, pub title: String, pub artist: String, pub secs: u32 }

#[derive(Clone)]
pub struct Audio { pub url: String, pub headers: Vec<(String, String)>, pub available_at: u64, id: String, pub size: u32, usual: bool } // size: cạnh ngắn của hình, 0 là tiếng
impl Audio {
    /// YouTube bắt chờ tới thời điểm này mới cho tải
    pub fn wait(&self) {
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs();
        std::thread::sleep(Duration::from_secs(self.available_at.saturating_sub(now).min(15)));
    }
    /// Luồng nhanh bị từ chối giữa chừng (nhiều video chỉ cho tải phần đầu): lấy luồng thường của cùng file.
    pub fn spare(&self) -> Option<Audio> {
        if self.usual { return None }
        let ask = || remember(&USUAL, &self.id, true);
        let s = ask().or_else(|_| { std::thread::sleep(Duration::from_secs(1)); ask() }).ok()?;
        *slot(&KNOWN, &self.id).lock().unwrap() = Some(s.clone()); // lần sau dùng luôn luồng thường
        let a = if self.size > 0 { s.pictures.into_iter().find(|p| p.size == self.size) } else { s.sound }?;
        a.wait();
        Some(a)
    }
}

#[derive(PartialEq, Debug)]
pub enum Input { Search(String), Video(String), List(String), Channel(String) }

pub fn app_dir() -> PathBuf { std::env::current_exe().unwrap().parent().unwrap().to_path_buf() }

fn command() -> Command {
    let d = app_dir();
    let mut c = Command::new(d.join("yt-dlp.exe"));
    c.args(["--ignore-config", "--no-warnings", "--socket-timeout", "15", "--js-runtimes"])
        .arg(format!("deno:{}", d.join("deno.exe").display()))
        .stdin(Stdio::null())
        .creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    c
}

fn json(args: &[&str]) -> Result<Value, String> {
    let o = command().args(args).output().map_err(|e| format!("Không chạy được yt-dlp: {e}"))?;
    if !o.status.success() {
        return Err(reason(&o.stderr));
    }
    serde_json::from_slice(&o.stdout).map_err(|e| format!("Dữ liệu yt-dlp không đọc được: {e}"))
}
fn reason(stderr: &[u8]) -> String {
    let e = String::from_utf8_lossy(stderr);
    e.lines().rev().find(|l| l.starts_with("ERROR")).unwrap_or("yt-dlp báo lỗi không rõ").trim_start_matches("ERROR: ").to_string()
}

/// Như `json` nhưng đưa ra từng mục ngay khi yt-dlp lấy được
fn each(args: &[&str], mut item: impl FnMut(Value)) -> Result<(), String> {
    let mut c = command().args(args).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().map_err(|e| format!("Không chạy được yt-dlp: {e}"))?;
    let (out, mut err) = (c.stdout.take().unwrap(), c.stderr.take().unwrap());
    let err = std::thread::spawn(move || { let mut b = vec![]; let _ = err.read_to_end(&mut b); b });
    for line in BufReader::new(out).split(b'\n').map_while(Result::ok) {
        if let Ok(v) = serde_json::from_slice(&line) { item(v); }
    }
    let ok = c.wait().map_err(|e| e.to_string())?.success();
    let err = err.join().unwrap_or_default();
    if ok { Ok(()) } else { Err(reason(&err)) }
}

/// Phân loại những gì người dùng dán hoặc gõ.
pub fn parse(text: &str) -> Result<Input, String> {
    let t = text.trim();
    let bare = t.trim_start_matches("https://").trim_start_matches("http://");
    let (host, rest) = bare.split_once('/').unwrap_or((bare, ""));
    let host = host.to_lowercase();
    let host = ["www.", "m.", "music."].iter().find_map(|p| host.strip_prefix(p)).unwrap_or(&host);
    if t.contains(char::is_whitespace) || !(host == "youtube.com" || host == "youtu.be") {
        return if t.starts_with("http") { Err("Chỉ nhận link YouTube.".into()) } else { Ok(Input::Search(t.into())) };
    }
    let (path, query) = rest.split_once('?').unwrap_or((rest, ""));
    let query = query.split('#').next().unwrap();
    let q = |k: &str| query.split('&').find_map(|p| p.strip_prefix(k)?.strip_prefix('=')).filter(|v| is_id(v));
    let seg: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
    let video = match seg[..] {
        [id] if host == "youtu.be" => Some(id),
        ["shorts" | "live" | "embed", id, ..] => Some(id),
        _ => q("v"),
    }.filter(|v| is_id(v));
    if let Some(l) = q("list") {
        if l == "WL" || l == "LL" { return Err("Danh sách này là riêng tư, cần đăng nhập nên app không lấy được.".into()) }
        // Mix (RD...) chỉ mở được kèm với một video. Link không ghi video thì bài gốc nằm ngay trong mã mix.
        let seed = ["RDAMVM", "RDMM", "RD"].iter().find_map(|p| l.strip_prefix(p)).filter(|v| v.len() == 11);
        return Ok(Input::List(match video.or(seed) {
            Some(v) if l.starts_with("RD") => format!("https://www.youtube.com/watch?v={v}&list={l}"),
            _ => format!("https://www.youtube.com/playlist?list={l}"),
        }));
    }
    if let Some(v) = video { return Ok(Input::Video(v.to_string())) }
    match seg[..] {
        [h, ..] if h.starts_with('@') && h.len() > 1 => Ok(Input::Channel(format!("https://www.youtube.com/{h}"))),
        [k @ ("channel" | "c" | "user"), n, ..] => Ok(Input::Channel(format!("https://www.youtube.com/{k}/{n}"))),
        _ => Err("Không nhận ra link này. Hãy dán link video, playlist hoặc kênh.".into()),
    }
}
fn is_id(s: &str) -> bool { !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_') }

fn s(v: &Value, k: &str) -> String { v[k].as_str().unwrap_or("").to_string() }

fn tracks(v: &Value) -> Vec<Track> {
    v["entries"].as_array().into_iter().flatten().filter_map(track).collect()
}
fn track(e: &Value) -> Option<Track> {
        let (id, title) = (s(e, "id"), s(e, "title"));
        let live = matches!(e["live_status"].as_str(), Some("is_live" | "is_upcoming"));
        if live || !is_id(&id) || id.len() != 11 || title.is_empty() || title == "[Private video]" || title == "[Deleted video]" { return None }
        let artist = ["channel", "uploader"].iter().map(|k| s(e, k)).find(|x| !x.is_empty()).unwrap_or_default();
        Some(Track { id, title, artist, secs: e["duration"].as_f64().unwrap_or(0.0) as u32 })
}

pub fn search(q: &str) -> Result<Vec<Track>, String> {
    Ok(tracks(&json(&["--flat-playlist", "-J", "--", &format!("ytsearch20:{q}")])?))
}

/// (tên, bài hát) của playlist, mix hoặc tab video của kênh. `part` nhận những bài đã có trong lúc còn đang tải.
pub fn list(url: &str, mut part: impl FnMut(&str, &[Track])) -> Result<(String, Vec<Track>), String> {
    let max = if url.ends_with("/videos") { "100" } else if url.contains("list=RD") { "50" } else { "1000" };
    let (mut title, mut t, mut shown) = (String::new(), vec![], 0);
    each(&["--flat-playlist", "--lazy-playlist", "--yes-playlist", "--playlist-end", max, "-j", "--", url], |v| {
        if title.is_empty() { title = s(&v, "playlist_title"); }
        let Some(mut x) = track(&v) else { return };
        if x.artist.is_empty() { x.artist = s(&v, "playlist_channel"); }
        t.push(x);
        // 12 bài đầu là đủ kín màn hình, sau đó mỗi 100 bài báo một lần
        if t.len() >= if shown == 0 { 12 } else { shown + 100 } { shown = t.len(); part(&title, &t); }
    })?;
    Ok((title, t))
}

/// (tên kênh, [(url, tên playlist)])
pub fn channel(url: &str) -> Result<(String, Vec<(String, String)>), String> {
    let lists = json(&["--flat-playlist", "--playlist-end", "100", "-J", "--", &format!("{url}/playlists")]);
    let v = match lists {
        Ok(v) => v,
        // Kênh không có playlist công khai nào: vẫn dùng được tab video
        Err(e) if e.contains("does not have a") => json(&["--flat-playlist", "--playlist-end", "1", "-J", "--", &format!("{url}/videos")])?,
        Err(e) => return Err(e),
    };
    let name = ["channel", "uploader", "title"].iter().map(|k| s(&v, k)).find(|x| !x.is_empty()).unwrap_or_default();
    let found = v["entries"].as_array().into_iter().flatten()
        .filter(|e| s(e, "url").contains("list=") && is_id(&s(e, "id")))
        .map(|e| (format!("https://www.youtube.com/playlist?list={}", s(e, "id")), s(e, "title"))).collect();
    Ok((name, found))
}

fn streams(id: &str) -> Result<Streams, String> { remember(&KNOWN, id, false) }
pub fn video(id: &str) -> Result<Track, String> { Ok(streams(id)?.track) }
pub fn resolve(id: &str) -> Result<Audio, String> { streams(id)?.sound.ok_or("Video này không có luồng tiếng phù hợp".into()) }
/// Độ phân giải tối đa, chọn trong Cài đặt
pub static MAX: AtomicU32 = AtomicU32::new(1080);
/// Chỉ hình, H.264. Không có mức nào đủ nhỏ thì lấy mức nhỏ nhất.
pub fn picture(id: &str) -> Result<Audio, String> { choose(streams(id)?.pictures, MAX.load(Ordering::Relaxed)).ok_or("Video này không có luồng hình phù hợp".into()) }
/// Hỏi trước để lúc bấm là có ngay
pub fn warm(id: &str) { let _ = streams(id); }

#[derive(Clone)]
struct Streams { track: Track, sound: Option<Audio>, pictures: Vec<Audio>, until: u64 }

/// Link dùng được vài giờ nên nhớ lại. Mỗi video một khoá: bấm lúc đang hỏi dở thì đợi chung kết quả đó.
type Slot = Arc<Mutex<Option<Streams>>>;
type Slots = Mutex<BTreeMap<String, Slot>>;
static KNOWN: Slots = Mutex::new(BTreeMap::new());
static USUAL: Slots = Mutex::new(BTreeMap::new());

fn slot(slots: &Slots, id: &str) -> Slot { slots.lock().unwrap().entry(id.into()).or_default().clone() }
/// Link không còn dùng được. Trả về false nếu vốn chưa có link nào.
pub fn forget(id: &str) -> bool { slot(&USUAL, id).lock().unwrap().take(); slot(&KNOWN, id).lock().unwrap().take().is_some() }

fn remember(slots: &Slots, id: &str, usual: bool) -> Result<Streams, String> {
    let slot = slot(slots, id);
    let mut known = slot.lock().unwrap();
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs();
    if let Some(s) = known.as_ref().filter(|s| s.until > now) { return Ok(s.clone()) }
    let (v, usual) = info(id, usual)?;
    let track = Track { id: id.into(), title: s(&v, "title"), artist: s(&v, "channel"), secs: v["duration"].as_f64().unwrap_or(0.0) as u32 };
    let mark = |a: Audio| Audio { id: id.into(), usual, ..a };
    let (sound, pictures) = (best_sound(&v).map(mark), pictures(&v).into_iter().map(mark).collect::<Vec<_>>());
    // Chừa đủ thời gian để nghe hết bài trước khi link hết hạn
    let until = sound.iter().chain(&pictures).filter_map(|a| expiry(&a.url)).min().unwrap_or(now + 3600).saturating_sub(track.secs as u64 + 900);
    let found = Streams { track, sound, pictures, until };
    *known = Some(found.clone());
    Ok(found)
}

/// Luồng "visionos" mở được ngay; mặc định của yt-dlp hay chọn luồng TV phải chờ thêm khoảng 5 giây.
/// Nhưng với nhiều video luồng nhanh chỉ tải được phần đầu, xem `Audio::spare`.
/// Lỗi cả hai thường do YouTube vừa thay đổi: tự cập nhật yt-dlp (tối đa một lần mỗi lần mở app) rồi thử lại.
fn info(id: &str, skip_fast: bool) -> Result<(Value, bool), String> {
    static UPDATED: Mutex<bool> = Mutex::new(false);
    let url = format!("https://www.youtube.com/watch?v={id}");
    let usual = || json(&["--no-playlist", "-J", "--", &url]);
    let fast = || json(&["--no-playlist", "--extractor-args", "youtube:player_client=visionos;skip=hls,dash", "-J", "--", &url]);
    if !skip_fast { if let Ok(v) = fast() { if best_sound(&v).is_some() { return Ok((v, false)) } } }
    usual().or_else(|e| {
        let video_problem = ["Private", "unavailable", "Sign in", "members", "copyright", "country"].iter().any(|w| e.contains(w));
        let mut done = UPDATED.lock().unwrap();
        if video_problem || *done { return Err(e) }
        *done = true;
        let _ = command().arg("-U").output();
        usual()
    }).map(|v| (v, true))
}

fn formats(v: &Value) -> impl Iterator<Item = &Value> { v["formats"].as_array().into_iter().flatten().filter(|f| f["protocol"] == "https" && f["url"].is_string()) }
fn codec<'a>(f: &'a Value, k: &str) -> &'a str { f[k].as_str().unwrap_or("none") }
fn audio(f: &Value) -> Audio {
    let headers = f["http_headers"].as_object().into_iter().flatten()
        .filter_map(|(k, v)| Some((k.clone(), v.as_str()?.to_string()))).collect();
    Audio { url: s(f, "url"), headers, available_at: f["available_at"].as_u64().unwrap_or(0), id: String::new(), size: 0, usual: false }
}
/// AAC, ưu tiên tiếng gốc (không phải lồng tiếng), không nén động
fn best_sound(v: &Value) -> Option<Audio> {
    formats(v).filter(|f| codec(f, "vcodec") == "none" && codec(f, "acodec").starts_with("mp4a"))
        .max_by_key(|f| { let id = s(f, "format_id"); (f["language_preference"].as_i64().unwrap_or(-1), !id.contains("drc"), id.starts_with("140"), f["abr"].as_f64().unwrap_or(0.0) as i64) })
        .map(audio)
}
/// Mỗi độ phân giải một luồng, từ nhỏ tới lớn, ưu tiên nhiều khung hình hơn
fn pictures(v: &Value) -> Vec<Audio> {
    // Video dọc 1080x1920 cũng là 1080p: tính theo cạnh ngắn
    let size = |f: &Value| f["height"].as_u64().map(|h| h.min(f["width"].as_u64().unwrap_or(h)) as u32);
    let mut best: BTreeMap<u32, ((i64, i64), Audio)> = BTreeMap::new();
    for f in formats(v).filter(|f| codec(f, "acodec") == "none" && codec(f, "vcodec").starts_with("avc1")) {
        let Some(size) = size(f).filter(|s| (1..=1080).contains(s)) else { continue };
        let rank = (f["fps"].as_f64().unwrap_or(0.0) as i64, f["tbr"].as_f64().unwrap_or(0.0) as i64);
        if best.get(&size).is_none_or(|b| rank >= b.0) { best.insert(size, (rank, Audio { size, ..audio(f) })); }
    }
    best.into_values().map(|b| b.1).collect()
}
fn choose(mut all: Vec<Audio>, max: u32) -> Option<Audio> {
    if all.is_empty() { return None }
    let i = all.iter().rposition(|p| p.size <= max).unwrap_or(0);
    Some(all.swap_remove(i))
}
fn expiry(url: &str) -> Option<u64> { url.split(['?', '&']).find_map(|p| p.strip_prefix("expire="))?.parse().ok() }

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn picks_streams() {
        let f = |id: &str, v: &str, a: &str, h: u64, lang: i64| serde_json::json!({"format_id": id, "vcodec": v, "acodec": a, "height": h, "protocol": "https", "url": format!("https://x/?expire=99&i={id}"), "language_preference": lang});
        let v = serde_json::json!({"formats": [f("139", "none", "mp4a.40.5", 0, -1), f("140-drc", "none", "mp4a.40.2", 0, 10), f("140-0", "none", "mp4a.40.2", 0, 10), f("140-1", "none", "mp4a.40.2", 0, -10), f("251", "none", "opus", 0, 10),
            f("136", "avc1.4d", "none", 720, -1), f("137", "avc1.64", "none", 1080, -1), f("401", "av01", "none", 2160, -1), f("266", "avc1.64", "none", 2160, -1), f("18", "avc1.42", "mp4a.40.2", 360, -1)]});
        assert!(best_sound(&v).unwrap().url.ends_with("i=140-0"));
        let at = |max| choose(pictures(&v), max).unwrap().url;
        assert!(at(1080).ends_with("i=137") && at(720).ends_with("i=136") && at(480).ends_with("i=136"));
        assert!(choose(vec![], 1080).is_none());
        assert_eq!(expiry(&best_sound(&v).unwrap().url), Some(99));
        assert!(best_sound(&serde_json::json!({})).is_none());
    }
    #[test]
    fn inputs() {
        let l = |s: &str| Ok(Input::List(s.into()));
        assert_eq!(parse("https://www.youtube.com/playlist?list=PL_a-1&si=x"), l("https://www.youtube.com/playlist?list=PL_a-1"));
        assert_eq!(parse("https://music.youtube.com/watch?v=abcdefghijk&list=PLx"), l("https://www.youtube.com/playlist?list=PLx"));
        assert_eq!(parse("https://www.youtube.com/watch?v=abcdefghijk&list=RDx"), l("https://www.youtube.com/watch?v=abcdefghijk&list=RDx"));
        assert_eq!(parse("https://www.youtube.com/playlist?list=RDabcdefghijk"), l("https://www.youtube.com/watch?v=abcdefghijk&list=RDabcdefghijk"));
        assert_eq!(parse("https://music.youtube.com/playlist?list=RDAMVMabcdefghijk"), l("https://www.youtube.com/watch?v=abcdefghijk&list=RDAMVMabcdefghijk"));
        assert_eq!(parse("https://www.youtube.com/playlist?list=RDCLAK5uy_kmPR"), l("https://www.youtube.com/playlist?list=RDCLAK5uy_kmPR"));
        assert_eq!(parse("https://youtu.be/dQw4w9WgXcQ?t=3"), Ok(Input::Video("dQw4w9WgXcQ".into())));
        assert_eq!(parse("youtube.com/@LofiGirl/videos"), Ok(Input::Channel("https://www.youtube.com/@LofiGirl".into())));
        assert_eq!(parse("sơn tùng mtp"), Ok(Input::Search("sơn tùng mtp".into())));
        assert!(parse("https://example.com/x").is_err());
        assert!(parse("https://www.youtube.com/playlist?list=WL").is_err());
    }
}
