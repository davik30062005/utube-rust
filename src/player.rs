//! Luồng phát nhạc.
use crate::stream::HttpSource;
use rodio::{Decoder, OutputStream, OutputStreamBuilder, Sink, Source};
use std::{f32::consts::FRAC_PI_2, sync::{atomic::{AtomicBool, Ordering::Relaxed}, mpsc::{self, RecvTimeoutError, Sender}, Arc, Mutex}, time::{Duration, Instant}};
#[cfg(windows)]
use windows::Win32::{Media::Audio::{eConsole, eRender, IMMDeviceEnumerator, MMDeviceEnumerator}, System::Com::{CoCreateInstance, CoInitializeEx, CoTaskMemFree, CLSCTX_ALL, COINIT_APARTMENTTHREADED}};

/// Play(mã lượt phát, nguồn, bắt đầu từ giây, số giây mix với bài đang phát)
pub enum Cmd { Play(u64, HttpSource, f32, f32), Pause(bool), Volume(f32), Seek(f32), Stop }
/// Số đầu tiên là mã lượt phát, để bỏ qua sự kiện của bài đã bị chuyển
pub enum Event { Position(u64, f32), Ended(u64), Failed(u64, String) }

/// `src` giữ lại để tạo nguồn đọc mới khi tua, `from` là giây mà sink hiện tại bắt đầu
struct Playing { gen: u64, sink: Sink, src: HttpSource, from: f32, out: Speaker, loud: Arc<Mutex<crate::tone::Loud>> }

/// Loa đang mở: `id` là loa mặc định của Windows lúc mở, `lost` bật khi loa báo lỗi (bị rút, đổi định dạng)
struct Speaker { stream: OutputStream, id: Option<String>, lost: Arc<AtomicBool>, since: Instant }
impl Speaker {
    fn open() -> Result<Self, String> {
        let (id, lost) = (default_id(), Arc::new(AtomicBool::new(false)));
        let flag = lost.clone();
        let mut stream = first().and_then(|b| b.with_error_callback(move |_| flag.store(true, Relaxed)).open_stream_or_fallback())
            .or_else(|_| OutputStreamBuilder::open_default_stream()).map_err(|e| format!("Không mở được loa: {e}"))?;
        stream.log_on_drop(false);
        Ok(Speaker { stream, id, lost, since: Instant::now() })
    }
    /// Người dùng đã chọn loa khác, hoặc loa này hỏng
    fn stale(&self) -> bool {
        let id = default_id();
        id.is_some() && (id != self.id || self.lost.load(Relaxed) && self.since.elapsed().as_secs() >= 2)
    }
}
#[cfg(not(test))]
fn first() -> Result<OutputStreamBuilder, rodio::StreamError> { OutputStreamBuilder::from_default_device() }

/// Tên loa mặc định hiện tại của macOS
#[cfg(target_os = "macos")]
fn system_default() -> Option<String> {
    use rodio::cpal::traits::{DeviceTrait, HostTrait};
    rodio::cpal::default_host().default_output_device()?.name().ok()
}
/// Mã loa mặc định hiện tại của Windows
#[cfg(windows)]
fn system_default() -> Option<String> {
    thread_local! { static E: Option<IMMDeviceEnumerator> = unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()
    }; }
    E.with(|e| unsafe {
        let id = e.as_ref()?.GetDefaultAudioEndpoint(eRender, eConsole).ok()?.GetId().ok()?;
        let s = id.to_string().ok();
        CoTaskMemFree(Some(id.0 as _));
        s
    })
}
#[cfg(not(test))]
use system_default as default_id;
#[cfg(test)]
use tests::{default_id, first};

// Đánh thức lượt đọc đang chờ mạng, nếu không thì đóng loa sẽ bị treo theo
impl Drop for Playing { fn drop(&mut self) { self.src.cancel(); } }

impl Playing {
    fn new(gen: u64, src: HttpSource, from: f32, volume: f32) -> Result<Self, String> {
        let out = Speaker::open()?;
        let mut p = Playing { gen, sink: Sink::connect_new(out.stream.mixer()), src, from: 0.0, out, loud: Default::default() };
        p.go(from, volume, false)?;
        Ok(p)
    }
    fn go(&mut self, secs: f32, volume: f32, paused: bool) -> Result<(), String> {
        let (src, start) = self.src.at(secs.max(0.0)).ok_or("File nhạc không có mục lục")?;
        self.sink = Sink::connect_new(self.out.stream.mixer()); // sink cũ dừng khi bị thay
        let len = src.len();
        let dec = Decoder::builder().with_data(src).with_byte_len(len).with_seekable(false).with_hint("m4a").build()
            .map_err(|e| format!("Không giải mã được: {e}"))?;
        self.sink.set_volume(volume);
        if paused { self.sink.pause(); }
        self.sink.append(crate::tone::Shaped::new(dec.skip_duration(Duration::from_secs_f32((secs - start).max(0.0))), self.loud.clone()));
        self.from = secs.max(0.0);
        Ok(())
    }
    fn at(&self) -> f32 { self.from + self.sink.get_pos().as_secs_f32() }
}

/// Bài cũ đang nhỏ dần trong lúc bài mới (nếu có) lớn dần
struct Fade { old: Playing, start: Instant, secs: f32, was: f32 }
impl Fade { fn new(old: Playing, secs: f32) -> Self { Fade { was: old.sink.volume(), old, start: Instant::now(), secs } } }

/// Âm lượng (bài cũ, bài mới) ở tiến độ t. Tổng công suất không đổi nên không bị hụt tiếng ở giữa.
fn gains(t: f32) -> (f32, f32) { let a = t.clamp(0.0, 1.0) * FRAC_PI_2; (a.cos(), a.sin()) }

#[cfg(test)]
mod tests {
    use super::*;
    use rodio::cpal::traits::{DeviceTrait, HostTrait};
    use crate::yt;
    /// Tên loa giả làm loa mặc định, để thử đổi loa mà không động vào cài đặt Windows
    static PICK: Mutex<Option<String>> = Mutex::new(None);
    fn devices() -> Vec<rodio::cpal::Device> { rodio::cpal::default_host().output_devices().unwrap().collect() }
    pub fn default_id() -> Option<String> { PICK.lock().unwrap().clone() }
    pub fn first() -> Result<OutputStreamBuilder, rodio::StreamError> {
        let n = default_id();
        OutputStreamBuilder::from_device(devices().into_iter().find(|d| d.name().ok() == n).ok_or(rodio::StreamError::NoDevice)?)
    }
    /// Cần mạng và ít nhất hai loa. Tắt tiếng.
    #[test] #[ignore]
    fn follows_speaker() {
        println!("loa mặc định: {:?}", system_default().is_some());
        let names: Vec<_> = devices().iter().filter_map(|d| d.name().ok()).collect();
        println!("{names:?}");
        assert!(names.len() > 1);
        *PICK.lock().unwrap() = Some(names[0].clone());
        let (etx, erx) = mpsc::channel();
        let tx = spawn(move |e| { let _ = etx.send(e); });
        tx.send(Cmd::Volume(0.0)).unwrap();
        tx.send(Cmd::Play(1, HttpSource::open(yt::resolve("UyBrEfSNaik").unwrap()).unwrap(), 20.0, 0.0)).unwrap();
        let t = Instant::now();
        let (mut step, mut was) = (0, 20.0f32);
        while t.elapsed().as_secs() < 14 {
            match erx.recv_timeout(Duration::from_secs(5)).unwrap() {
                Event::Position(_, s) => { println!("{:.1}s: giây {s:.2}", t.elapsed().as_secs_f32()); assert!(s >= was - 0.1 && s - was < 1.5, "nhảy từ {was} tới {s}"); was = s; }
                Event::Ended(_) => panic!("hết sớm"),
                Event::Failed(_, e) => panic!("{e}"),
            }
            if t.elapsed().as_secs() / 4 > step { step += 1; let n = &names[step as usize % 2]; println!("đổi sang {n}"); *PICK.lock().unwrap() = Some(n.clone()); }
        }
        assert!(was > 29.0);
    }
    /// Độ to thật của nhạc hay nghe (id trong biến IDS)
    #[test] #[ignore]
    fn measure() {
        let ids = std::env::var("IDS").unwrap();
        std::thread::scope(|s| for id in ids.split(',') { s.spawn(move || {
            let r = (|| {
                let src = HttpSource::open(yt::resolve(id)?)?;
                let (r, _) = src.at(30.0).ok_or("mục lục")?;
                let len = r.len();
                let d = Decoder::builder().with_data(r).with_byte_len(len).with_seekable(false).with_hint("m4a").build().map_err(|e| e.to_string())?;
                let l = Arc::new(Mutex::new(crate::tone::Loud::default()));
                let x: Vec<f32> = d.take_duration(Duration::from_secs(60)).collect();
                let rms = 10.0 * (x.iter().map(|s| s * s).sum::<f32>() / x.len() as f32).log10();
                crate::tone::Shaped::new(rodio::buffer::SamplesBuffer::new(2, 44100, x), l.clone()).for_each(drop);
                let v = l.lock().unwrap().lufs();
                Ok::<_, String>((v, rms))
            })();
            println!("độ to {id}: {r:?}");
        }); });
    }
    #[test]
    fn equal_power() {
        for i in 0..=10 { let (a, b) = super::gains(i as f32 / 10.0); assert!((a * a + b * b - 1.0).abs() < 1e-5); }
        assert!(super::gains(0.0).1 < 1e-6 && super::gains(1.0).0 < 1e-6);
    }
}

pub fn spawn(on: impl Fn(Event) + Send + 'static) -> Sender<Cmd> {
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let mut cur: Option<Playing> = None;
        let mut volume = 0.5f32;
        let mut fade: Option<Fade> = None;
        let mut last = Instant::now();
        loop {
            match rx.recv_timeout(Duration::from_millis(if fade.is_some() { 25 } else { 500 })) {
                Ok(Cmd::Play(gen, src, from, mix)) => {
                    let new = Playing::new(gen, src, from, if mix > 0.0 { 0.0 } else { volume });
                    if mix > 0.0 { if let Some(old) = cur.take() { fade = Some(Fade::new(old, mix)); } }
                    match new {
                        Ok(p) => { if fade.as_ref().is_none_or(|f| f.secs != mix) { p.sink.set_volume(volume); } cur = Some(p) }
                        Err(e) => { cur = None; on(Event::Failed(gen, e)) }
                    }
                }
                Ok(Cmd::Seek(s)) => if let Some(c) = &mut cur {
                    let paused = c.sink.is_paused();
                    if let Err(e) = c.go(s, volume, paused) { on(Event::Failed(c.gen, e)); cur = None; }
                    else { on(Event::Position(c.gen, s)); }
                },
                Ok(Cmd::Pause(p)) => { fade = None; if let Some(c) = &cur { c.sink.set_volume(volume) } if let Some(c) = &cur { if p { c.sink.pause() } else { c.sink.play() } } }
                Ok(Cmd::Volume(v)) => { volume = v; crate::tone::volume(v); if let Some(c) = &cur { c.sink.set_volume(v) } }
                // Tắt êm trong 0,4 giây thay vì cắt ngang
                Ok(Cmd::Stop) => if let Some(old) = cur.take() {
                    if !old.sink.is_paused() { fade = Some(Fade::new(old, 0.4)); }
                },
                Err(RecvTimeoutError::Timeout) => {}
                Err(RecvTimeoutError::Disconnected) => return,
            }
            if let Some(f) = &fade {
                let k = f.start.elapsed().as_secs_f32() / f.secs;
                let (a, b) = gains(k);
                f.old.sink.set_volume(f.was * a);
                if f.secs > 1.0 { if let Some(c) = &cur { c.sink.set_volume(volume * b); } }
                if k >= 1.0 { fade = None; }
            }
            let Some(c) = &mut cur else { continue };
            if last.elapsed().as_millis() < 450 && !c.sink.empty() { continue }
            last = Instant::now();
            // Đổi loa trong Windows thì phát tiếp ở loa mới, đúng chỗ đang nghe. Chưa mở được thì lần sau thử lại.
            if !c.sink.empty() && c.out.stale() {
                if let Ok(out) = Speaker::open() {
                    let (at, paused) = (c.at(), c.sink.is_paused());
                    c.out = out;
                    fade = None;
                    if let Err(e) = c.go(at, volume, paused) { on(Event::Failed(c.gen, e)); cur = None; }
                    continue
                }
            }
            if c.sink.empty() {
                let (gen, err) = (c.gen, c.src.shared().error());
                cur = None;
                on(match err { Some(e) => Event::Failed(gen, e), None => Event::Ended(gen) });
            } else if !c.sink.is_paused() {
                on(Event::Position(c.gen, c.at()));
            }
        }
    });
    tx
}
