//! Đọc nhạc qua HTTP theo từng khúc, tải trước vài khúc ở luồng riêng.
//! Chỉ giữ vài MB trong RAM dù bài dài mấy tiếng.
use crate::yt::Audio;
use std::{collections::{BTreeMap, BTreeSet}, io::{self, Read, Seek, SeekFrom}, sync::{Arc, Condvar, Mutex}, time::Duration};

const CHUNK: u64 = 512 * 1024;

#[derive(Default)]
struct State { reader: u64, busy: BTreeSet<u64>, chunks: BTreeMap<u64, Arc<Vec<u8>>>, want: u64, closed: bool, error: Option<String> }

pub struct Shared { state: Mutex<State>, wake: Condvar }
impl Shared {
    pub fn error(&self) -> Option<String> { self.state.lock().unwrap().error.clone() }
    /// Ngừng tải và đánh thức lượt đọc đang chờ
    pub fn close(&self) { self.state.lock().unwrap().closed = true; self.wake.notify_all(); }
}

struct Closer(Arc<Shared>);
impl Drop for Closer { fn drop(&mut self) { self.0.close(); } }

#[derive(Default)]
struct Index { init: Vec<u8>, segments: Vec<(f32, u64)> } // phần đầu file, và (giây bắt đầu, vị trí) của từng đoạn

/// Đọc các hộp MP4 ở đầu file để lấy phần khởi tạo (ftyp+moov) và mục lục (sidx).
fn parse_index(b: &[u8]) -> Option<Index> {
    let u32_at = |p: usize| Some(u32::from_be_bytes(b.get(p..p + 4)?.try_into().ok()?));
    let u64_at = |p: usize| Some(u64::from_be_bytes(b.get(p..p + 8)?.try_into().ok()?));
    let (mut p, mut init) = (0usize, 0usize);
    loop {
        let size = u32_at(p)? as usize;
        if size < 8 { return None }
        match b.get(p + 4..p + 8)? {
            b"moov" => init = p + size,
            b"sidx" => {
                let scale = u32_at(p + 16)? as f32;
                let (first, mut q) = if b[p + 8] == 0 { (u32_at(p + 24)? as u64, p + 28) } else { (u64_at(p + 28)?, p + 36) };
                let count = u32_at(q)? & 0xffff;
                q += 4;
                let (mut at, mut t) = ((p + size) as u64 + first, 0u64);
                let mut segments = Vec::with_capacity(count as usize);
                for _ in 0..count {
                    segments.push((t as f32 / scale, at));
                    at += (u32_at(q)? & 0x7fff_ffff) as u64;
                    t += u32_at(q + 4)? as u64;
                    q += 12;
                }
                return (init > 0 && !segments.is_empty()).then(|| Index { init: b[..init].to_vec(), segments });
            }
            _ => {}
        }
        p += size;
    }
}

/// Nội dung đọc ra = phần khởi tạo + file từ vị trí `base`. Lúc mở bài thì prefix = 0, base = 0.
pub struct HttpSource { shared: Arc<Shared>, life: Arc<Closer>, index: Arc<Index>, len: u64, pos: u64, prefix: u64, base: u64, id: u64 }

fn get(agent: &ureq::Agent, a: &Audio, i: u64) -> Result<(Vec<u8>, u64), String> {
    let mut last = String::new();
    for attempt in 0..4 {
        if attempt > 0 { std::thread::sleep(Duration::from_millis(400 << attempt)); }
        let mut r = agent.get(&a.url).set("Range", &format!("bytes={}-{}", i * CHUNK, (i + 1) * CHUNK - 1));
        for (k, v) in &a.headers { r = r.set(k, v); }
        match r.call() {
            Ok(resp) => {
                let total = resp.header("Content-Range").and_then(|h| h.rsplit('/').next()?.parse().ok());
                let Some(total) = total else { return Err("Máy chủ không hỗ trợ tải từng phần".into()) };
                let mut b = Vec::with_capacity(CHUNK as usize);
                match resp.into_reader().take(CHUNK).read_to_end(&mut b) {
                    Ok(_) if b.len() as u64 == CHUNK.min(total - i * CHUNK) => return Ok((b, total)),
                    Ok(_) => last = "Tải thiếu dữ liệu".into(),
                    Err(e) => last = e.to_string(),
                }
            }
            Err(ureq::Error::Status(c @ (403 | 404 | 410), _)) => return Err(format!("YouTube từ chối luồng nhạc (HTTP {c})")),
            Err(ureq::Error::Status(c, _)) => last = format!("HTTP {c}"),
            Err(_) => last = "Mất kết nối mạng".into(),
        }
    }
    Err(last)
}

/// Như `get`, nhưng bị từ chối thì đổi sang luồng thường rồi tải tiếp đúng chỗ. `len`: độ dài file đang đọc dở.
fn fetch(agent: &ureq::Agent, a: &mut Audio, i: u64, len: Option<u64>) -> Result<(Vec<u8>, u64), String> {
    let e = match get(agent, a, i) { Err(e) if e.contains("HTTP 403") => e, r => return r };
    *a = a.spare().ok_or(e)?;
    let (b, total) = get(agent, a, i)?;
    if len.is_some_and(|l| l != total) { return Err("YouTube đổi sang bản khác của bài này".into()) }
    Ok((b, total))
}

impl HttpSource {
    pub fn open(a: Audio) -> Result<Self, String> { Self::open_with(a, 1, 4) }
    /// Hình nặng gấp nhiều lần tiếng: tải song song và trữ trước nhiều hơn
    pub fn open_video(a: Audio) -> Result<Self, String> { Self::open_with(a, 3, 8) }
    fn open_with(a: Audio, workers: usize, ahead: u64) -> Result<Self, String> {
        a.wait();
        let agent = ureq::AgentBuilder::new().timeout_connect(Duration::from_secs(10)).timeout_read(Duration::from_secs(15)).build();
        let mut a = a;
        let (first, len) = fetch(&agent, &mut a, 0, None)?;
        let mut st = State::default();
        let index = Arc::new(parse_index(&first).unwrap_or_default());
        st.chunks.insert(0, Arc::new(first));
        let shared = Arc::new(Shared { state: Mutex::new(st), wake: Condvar::new() });
        for _ in 0..workers {
        let (sh, agent, mut a) = (shared.clone(), agent.clone(), a.clone());
        std::thread::spawn(move || {
            let count = len.div_ceil(CHUNK);
            loop {
                let i = {
                    let mut st = sh.state.lock().unwrap();
                    loop {
                        if st.closed { return }
                        let w = st.want;
                        st.chunks.retain(|&k, _| k + 1 >= w && k <= w + ahead);
                        if let Some(i) = (w..(w + ahead).min(count)).find(|i| !st.chunks.contains_key(i) && !st.busy.contains(i)) { st.busy.insert(i); break i }
                        st = sh.wake.wait(st).unwrap();
                    }
                };
                let r = fetch(&agent, &mut a, i, Some(len));
                let mut st = sh.state.lock().unwrap();
                st.busy.remove(&i);
                match r {
                    Ok((b, _)) => { st.chunks.insert(i, Arc::new(b)); }
                    Err(e) => st.error = Some(e),
                }
                sh.wake.notify_all();
                if st.error.is_some() { return }
            }
        });
        }
        let life = Arc::new(Closer(shared.clone()));
        Ok(HttpSource { shared, life, index, len, pos: 0, prefix: 0, base: 0, id: 0 })
    }
    pub fn len(&self) -> u64 { self.prefix + self.len - self.base }

    /// Nguồn đọc mới bắt đầu ở đoạn chứa giây `secs`, kèm giây bắt đầu của đoạn. Nguồn đọc cũ sẽ ngừng.
    pub fn at(&self, secs: f32) -> Option<(HttpSource, f32)> {
        let i = self.index.segments.partition_point(|s| s.0 <= secs).checked_sub(1)?;
        let (start, base) = self.index.segments[i];
        let mut st = self.shared.state.lock().unwrap();
        st.reader += 1;
        let id = st.reader;
        drop(st);
        self.shared.wake.notify_all();
        Some((HttpSource { shared: self.shared.clone(), life: self.life.clone(), index: self.index.clone(), len: self.len,
            pos: 0, prefix: self.index.init.len() as u64, base, id }, start))
    }
    /// Bỏ nguồn đọc hiện tại; vẫn tạo được nguồn mới bằng `at`
    pub fn cancel(&self) { self.shared.state.lock().unwrap().reader += 1; self.shared.wake.notify_all(); }
    pub fn shared(&self) -> Arc<Shared> { self.shared.clone() }
}

impl Read for HttpSource {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        if self.pos >= self.len() || out.is_empty() { return Ok(0) }
        if self.pos < self.prefix {
            let n = (&self.index.init[self.pos as usize..]).read(out)?;
            self.pos += n as u64;
            return Ok(n)
        }
        let file = self.base + self.pos - self.prefix;
        let i = file / CHUNK;
        let mut st = self.shared.state.lock().unwrap();
        if st.closed || st.reader != self.id { return Err(io::Error::other("đã dừng đọc")) }
        if st.want != i { st.want = i; self.shared.wake.notify_all(); }
        let c = loop {
            if let Some(c) = st.chunks.get(&i) { break c.clone() }
            if let Some(e) = &st.error { return Err(io::Error::other(e.clone())) }
            st = self.shared.wake.wait(st).unwrap();
            if st.closed || st.reader != self.id { return Err(io::Error::other("đã dừng đọc")) }
        };
        drop(st);
        let off = (file % CHUNK) as usize;
        let n = out.len().min(c.len() - off);
        out[..n].copy_from_slice(&c[off..off + n]);
        self.pos += n as u64;
        Ok(n)
    }
}
impl Seek for HttpSource {
    fn seek(&mut self, p: SeekFrom) -> io::Result<u64> {
        let n = match p {
            SeekFrom::Start(x) => x as i64,
            SeekFrom::End(x) => self.len() as i64 + x,
            SeekFrom::Current(x) => self.pos as i64 + x,
        };
        if n < 0 { return Err(io::ErrorKind::InvalidInput.into()) }
        self.pos = n as u64;
        Ok(self.pos)
    }
}
