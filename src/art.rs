//! Ảnh bìa: tải khi cần hiển thị, thu nhỏ đúng cỡ, bo góc sẵn, và chỉ giữ một lượng nhỏ trong RAM.
use crate::{App, Media};
use slint::{Color, ComponentHandle, Image, Rgba8Pixel, SharedPixelBuffer, Weak};
use std::{cell::RefCell, collections::{HashMap, HashSet}, io::Read, sync::{Arc, Condvar, Mutex}, time::Duration};

const CACHE_BYTES: usize = 10 << 20;
type Key = (String, u32); // (id video, cạnh tính bằng pixel thật)

#[derive(Default)]
struct Queue { jobs: Mutex<Vec<Key>>, wake: Condvar }

struct Cache {
    app: Weak<App>, queue: Arc<Queue>,
    images: HashMap<Key, (Image, u64)>, asked: HashSet<Key>, tints: HashMap<String, Color>,
    clock: u64, bytes: usize,
}
thread_local! { static A: RefCell<Option<Cache>> = const { RefCell::new(None) }; }

pub fn install(app: &App) {
    let queue = Arc::new(Queue::default());
    for _ in 0..3 { let q = queue.clone(); std::thread::spawn(move || worker(q)); }
    A.with(|a| *a.borrow_mut() = Some(Cache {
        app: app.as_weak(), queue, images: HashMap::new(), asked: HashSet::new(), tints: HashMap::new(), clock: 0, bytes: 0,
    }));
    let m = app.global::<Media>();
    m.on_wave(|w, h, scale, amp, phase| slint::Image::from_rgba8_premultiplied(wave(w.max(1) as u32, h.max(1) as u32, scale, amp, phase)));
    m.on_art(|id, size, _| A.with(|a| a.borrow_mut().as_mut().map(|c| c.get(id.as_str(), size as u32)).unwrap_or_default()));
    m.on_tint(|id, _| A.with(|a| a.borrow().as_ref().and_then(|c| c.tints.get(id.as_str()).copied()))
        .unwrap_or(Color::from_rgb_u8(0x1c, 0x3a, 0x40)));
}

impl Cache {
    fn get(&mut self, id: &str, size: u32) -> Image {
        let scale = self.app.upgrade().map_or(1.0, |a| a.window().scale_factor());
        let key = (id.to_string(), (size as f32 * scale).round() as u32);
        self.clock += 1;
        if let Some(x) = self.images.get_mut(&key) { x.1 = self.clock; return x.0.clone() }
        if self.asked.insert(key.clone()) {
            let mut j = self.queue.jobs.lock().unwrap();
            j.push(key);
            // Cuộn nhanh: bỏ bớt ảnh cũ đang chờ, chúng sẽ được hỏi lại nếu còn hiện ra
            if j.len() > 60 { for k in j.drain(..20) { self.asked.remove(&k); } }
            self.queue.wake.notify_one();
        }
        Image::default()
    }
    fn put(&mut self, key: Key, buf: SharedPixelBuffer<Rgba8Pixel>, tint: Color) {
        self.asked.remove(&key);
        self.tints.insert(key.0.clone(), tint);
        self.bytes += (key.1 * key.1 * 4) as usize;
        self.clock += 1;
        self.images.insert(key, (Image::from_rgba8(buf), self.clock));
        while self.bytes > CACHE_BYTES && self.images.len() > 1 {
            let old = self.images.iter().min_by_key(|(_, v)| v.1).unwrap().0.clone();
            self.bytes -= (old.1 * old.1 * 4) as usize;
            self.images.remove(&old);
        }
    }
}

fn worker(q: Arc<Queue>) {
    let agent = ureq::AgentBuilder::new().timeout(Duration::from_secs(12)).build();
    loop {
        let key = {
            let mut j = q.jobs.lock().unwrap();
            loop { if let Some(k) = j.pop() { break k } j = q.wake.wait(j).unwrap(); } // mới hỏi thì làm trước
        };
        // Lỗi mạng thì để ô trống, không hỏi lại liên tục
        let Some((buf, tint)) = load(&agent, &key.0, key.1) else { continue };
        let _ = slint::invoke_from_event_loop(move || {
            let app = A.with(|a| a.borrow_mut().as_mut().and_then(|c| { c.put(key, buf, tint); c.app.upgrade() }));
            if let Some(app) = app { let m = app.global::<Media>(); m.set_rev(m.get_rev().wrapping_add(1)); }
        });
    }
}

fn load(agent: &ureq::Agent, id: &str, size: u32) -> Option<(SharedPixelBuffer<Rgba8Pixel>, Color)> {
    let names: &[&str] = if size > 180 { &["sddefault", "hqdefault"] } else { &["mqdefault"] };
    let bytes = names.iter().find_map(|n| {
        let r = agent.get(&format!("https://i.ytimg.com/vi/{id}/{n}.jpg")).call().ok()?;
        let mut b = Vec::new();
        r.into_reader().take(2 << 20).read_to_end(&mut b).ok()?;
        Some(b)
    })?;
    let img = image::load_from_memory_with_format(&bytes, image::ImageFormat::Jpeg).ok()?.into_rgb8();
    let (w, h) = img.dimensions();
    // Khung hình thật là 16:9 nằm giữa (bản 4:3 có viền đen trên dưới); lấy ô vuông ở giữa
    let side = h.min(w * 9 / 16);
    let sq = image::imageops::crop_imm(&img, (w - side) / 2, (h - side) / 2, side, side).to_image();
    let sq = image::imageops::resize(&sq, size, size, image::imageops::FilterType::Triangle);

    // Màu chủ đạo: trung bình, ưu tiên điểm ảnh rực màu, rồi làm tối cho chữ trắng dễ đọc
    let (mut sum, mut total) = ([0f32; 3], 0f32);
    for p in sq.pixels() {
        let [r, g, b] = p.0.map(f32::from);
        let (hi, lo) = (r.max(g).max(b), r.min(g).min(b));
        let w = 1.0 + (hi - lo) * (hi - lo) / 60.0;
        for (s, c) in sum.iter_mut().zip([r, g, b]) { *s += c * w; }
        total += w;
    }
    let avg = sum.map(|s| s / total);
    let k = 105.0 / avg.iter().cloned().fold(40.0, f32::max);
    let tint = Color::from_rgb_u8((avg[0] * k) as u8, (avg[1] * k) as u8, (avg[2] * k) as u8);

    let radius = size as f32 * if size > 150 { 0.055 } else { 0.13 };
    let mut out = SharedPixelBuffer::<Rgba8Pixel>::new(size, size);
    for (i, (o, p)) in out.make_mut_slice().iter_mut().zip(sq.pixels()).enumerate() {
        let (x, y) = ((i as u32 % size) as f32 + 0.5, (i as u32 / size) as f32 + 0.5);
        let s = size as f32;
        let dx = (radius - x).max(x - (s - radius)).max(0.0);
        let dy = (radius - y).max(y - (s - radius)).max(0.0);
        let a = (radius - (dx * dx + dy * dy).sqrt() + 0.5).clamp(0.0, 1.0);
        *o = Rgba8Pixel { r: p[0], g: p[1], b: p[2], a: (a * 255.0) as u8 };
    }
    Some((out, tint))
}

/// Đường sóng dày 4px, biên độ 3px, mỗi nhịp 28px; khử răng cưa theo khoảng cách tới đường.
fn wave(w: u32, h: u32, scale: f32, amp: f32, phase: f32) -> slint::SharedPixelBuffer<slint::Rgba8Pixel> {
    let mut b = slint::SharedPixelBuffer::new(w, h);
    let (r, a, k) = (2.0 * scale, 3.0 * scale * amp, std::f32::consts::TAU / (28.0 * scale));
    let (first, last) = (r, (w as f32 - r).max(r));
    // Mỗi cột: tâm đường, độ nghiêng (để nét dày đều) và phần lùi vào ở hai đầu bo tròn
    let cols: Vec<(f32, f32, f32)> = (0..w).map(|x| {
        let x = x as f32 + 0.5;
        let on = x.clamp(first, last);
        let (s, c) = ((on - phase * scale) * k).sin_cos();
        (h as f32 / 2.0 + a * s, 1.0 / (1.0 + (a * k * c).powi(2)).sqrt(), x - on)
    }).collect();
    for (i, p) in b.make_mut_slice().iter_mut().enumerate() {
        let (mid, slope, out) = cols[i % w as usize];
        let d = ((i as u32 / w) as f32 + 0.5 - mid) * slope;
        let v = (r + 0.5 - d.hypot(out)).clamp(0.0, 1.0);
        *p = slint::Rgba8Pixel::new((255.0 * v) as u8, (154.0 * v) as u8, (92.0 * v) as u8, (255.0 * v) as u8);
    }
    b
}

#[cfg(test)]
mod tests {
    #[test]
    fn wave_moves_and_flattens() {
        let row = |amp, phase, x: usize| { let b = super::wave(300, 27, 1.5, amp, phase); let s = b.as_slice(); (0..27).map(|y| y as f32 * s[y * 300 + x].a as f32).sum::<f32>() / (0..27).map(|y| s[y * 300 + x].a as f32).sum::<f32>() };
        assert!((row(0.0, 0.0, 50) - row(0.0, 9.0, 80)).abs() < 0.1); // thẳng
        assert!((row(1.0, 0.0, 50) - row(1.0, 14.0, 50)).abs() > 3.0); // nửa nhịp sau thì ở phía bên kia
        assert!((row(1.0, 0.0, 50) - row(1.0, 28.0, 50)).abs() < 0.1); // hết một nhịp thì khớp lại, không giật
    }
}
