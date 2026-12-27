//! Luồng phát nhạc.
use crate::stream::HttpSource;
use rodio::{Decoder, OutputStream, OutputStreamBuilder, Sink, Source};
use std::{f32::consts::FRAC_PI_2, sync::mpsc::{self, RecvTimeoutError, Sender}, time::{Duration, Instant}};

/// Play(mã lượt phát, nguồn, bắt đầu từ giây, số giây mix với bài đang phát)
pub enum Cmd { Play(u64, HttpSource, f32, f32), Pause(bool), Volume(f32), Seek(f32), Stop }
/// Số đầu tiên là mã lượt phát, để bỏ qua sự kiện của bài đã bị chuyển
pub enum Event { Position(u64, f32), Ended(u64), Failed(u64, String) }

/// `src` giữ lại để tạo nguồn đọc mới khi tua, `from` là giây mà sink hiện tại bắt đầu
struct Playing { gen: u64, sink: Sink, src: HttpSource, from: f32, out: OutputStream }

// Đánh thức lượt đọc đang chờ mạng, nếu không thì đóng loa sẽ bị treo theo
impl Drop for Playing { fn drop(&mut self) { self.src.cancel(); } }

impl Playing {
    fn new(gen: u64, src: HttpSource, from: f32, volume: f32) -> Result<Self, String> {
        // Mở lại thiết bị cho mỗi bài để theo đúng tai nghe/loa mặc định hiện tại
        let mut out = OutputStreamBuilder::open_default_stream().map_err(|e| format!("Không mở được loa: {e}"))?;
        out.log_on_drop(false);
        let mut p = Playing { gen, sink: Sink::connect_new(out.mixer()), src, from: 0.0, out };
        p.go(from, volume, false)?;
        Ok(p)
    }
    fn go(&mut self, secs: f32, volume: f32, paused: bool) -> Result<(), String> {
        let (src, start) = self.src.at(secs.max(0.0)).ok_or("File nhạc không có mục lục")?;
        self.sink = Sink::connect_new(self.out.mixer()); // sink cũ dừng khi bị thay
        let len = src.len();
        let dec = Decoder::builder().with_data(src).with_byte_len(len).with_seekable(false).with_hint("m4a").build()
            .map_err(|e| format!("Không giải mã được: {e}"))?;
        self.sink.set_volume(volume);
        if paused { self.sink.pause(); }
        self.sink.append(crate::tone::Shaped::new(dec.skip_duration(Duration::from_secs_f32((secs - start).max(0.0)))));
        self.from = secs.max(0.0);
        Ok(())
    }
}

/// Bài cũ đang nhỏ dần trong lúc bài mới (nếu có) lớn dần
struct Fade { old: Playing, start: Instant, secs: f32, was: f32 }
impl Fade { fn new(old: Playing, secs: f32) -> Self { Fade { was: old.sink.volume(), old, start: Instant::now(), secs } } }

/// Âm lượng (bài cũ, bài mới) ở tiến độ t. Tổng công suất không đổi nên không bị hụt tiếng ở giữa.
fn gains(t: f32) -> (f32, f32) { let a = t.clamp(0.0, 1.0) * FRAC_PI_2; (a.cos(), a.sin()) }

#[cfg(test)]
mod tests {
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
                Ok(Cmd::Volume(v)) => { volume = v; if let Some(c) = &cur { c.sink.set_volume(v) } }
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
            let Some(c) = &cur else { continue };
            if last.elapsed().as_millis() < 450 && !c.sink.empty() { continue }
            last = Instant::now();
            if c.sink.empty() {
                let (gen, err) = (c.gen, c.src.shared().error());
                cur = None;
                on(match err { Some(e) => Event::Failed(gen, e), None => Event::Ended(gen) });
            } else if !c.sink.is_paused() {
                on(Event::Position(c.gen, c.from + c.sink.get_pos().as_secs_f32()));
            }
        }
    });
    tx
}
