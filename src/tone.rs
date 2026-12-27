//! Chỉnh âm sắc (trầm, giữa, cao) và cân bằng âm lượng giữa các bài, áp dụng ngay khi đang phát.
use rodio::{ChannelCount, SampleRate, Source};
use std::{collections::VecDeque, f32::consts::TAU, sync::{atomic::{AtomicU32, Ordering::Relaxed}, Arc, Mutex}, time::Duration};

/// Ba mức tính bằng dB
#[derive(Clone, Copy, PartialEq, Default)]
pub struct Tone { pub gains: [f32; 3], pub level: bool }
static TONE: Mutex<Tone> = Mutex::new(Tone { gains: [0.0; 3], level: false });
pub fn set(t: Tone) { *TONE.lock().unwrap() = t; }

const BLOCK: u32 = 256; // số khung giữa hai lần xem lại cài đặt
const AIM: f32 = -9.0; // LUFS
const CUT: f32 = 4.0; // hạ và nâng tối đa (dB)
const LIFT: f32 = 9.0;

/// Âm lượng của app. Nó được nhân sau bước này, nên vặn càng nhỏ thì càng nhiều chỗ trống để tăng mà không bị rè
static VOLUME: AtomicU32 = AtomicU32::new(0x3f80_0000);
pub fn volume(v: f32) { VOLUME.store(v.to_bits(), Relaxed); }
fn top() -> f32 { 0.98 / f32::from_bits(VOLUME.load(Relaxed)).clamp(0.05, 1.0) }

/// Nâng hoặc hạ cả phần dưới (`low`) hay phần trên tần số `f` (công thức RBJ)
fn shelf(low: bool, f: f32, q: f32, db: f32, rate: f32) -> [f32; 5] {
    let a = 10f32.powf(db / 40.0);
    let (sin, cos) = (TAU * (f / rate).min(0.45)).sin_cos();
    let (c, s) = if low { (cos, 1.0) } else { (-cos, -1.0) }; // tần số cao là tần số trầm soi gương
    let r = 2.0 * a.sqrt() * sin / (2.0 * q);
    let a0 = (a + 1.0) + (a - 1.0) * c + r;
    [a * ((a + 1.0) - (a - 1.0) * c + r), s * 2.0 * a * ((a - 1.0) - (a + 1.0) * c), a * ((a + 1.0) - (a - 1.0) * c - r), s * -2.0 * ((a - 1.0) + (a + 1.0) * c), (a + 1.0) + (a - 1.0) * c - r].map(|v| v / a0)
}
/// 0 = trầm dưới 120 Hz, 1 = giữa quanh 1,5 kHz, 2 = cao trên 6 kHz
fn filter(band: usize, db: f32, rate: f32) -> [f32; 5] {
    match band {
        0 => shelf(true, 120.0, 0.707, db, rate),
        1 => {
            let a = 10f32.powf(db / 40.0);
            let (sin, cos) = (TAU * (1500.0 / rate).min(0.45)).sin_cos();
            let al = sin / 1.4;
            [1.0 + al * a, -2.0 * cos, 1.0 - al * a, -2.0 * cos, 1.0 - al / a].map(|v| v / (1.0 + al / a))
        }
        _ => shelf(false, 6000.0, 0.707, db, rate),
    }
}

/// Độ to của một bài: công suất từng khối 0,4 giây đã qua bộ lọc giống tai người (chuẩn BS.1770).
/// Giữ chung cho cả bài để tua hay đổi loa không phải đo lại.
#[derive(Default)]
pub struct Loud { blocks: VecDeque<f32> }
impl Loud {
    fn add(&mut self, p: f32) {
        if p < 1.17e-7 { return } // im lặng, dưới -70
        self.blocks.push_back(p);
        if self.blocks.len() > 1500 { self.blocks.pop_front(); }
    }
    /// LUFS. Đoạn nhỏ hơn mức chung 10 dB không tính, nên khúc dạo đầu êm không làm lệch cả bài
    pub fn lufs(&self) -> Option<f32> {
        let mean = |min: f32| { let (s, n) = self.blocks.iter().filter(|p| **p >= min).fold((0.0, 0), |(s, n), p| (s + p, n + 1)); (n > 0).then(|| s / n as f32) };
        Some(-0.691 + 10.0 * mean(mean(0.0)? * 0.1)?.log10())
    }
    /// Số dB cần cộng. Mới nghe vài giây thì chưa tin hẳn
    fn gain(&self) -> f32 {
        let sure = self.blocks.len() as f32 / (self.blocks.len() as f32 + 6.0);
        self.lufs().map_or(0.0, |l| (AIM - l).clamp(-CUT, LIFT) * sure)
    }
}

/// Hạ đỉnh nhìn trước vài mili giây: đỉnh không bao giờ vượt trần mà không bị rè
#[derive(Default)]
struct Limit { buf: VecDeque<f32>, low: VecDeque<(u64, f32)>, ease: VecDeque<f32>, sum: f64, t: u64, hold: f32 }

type Pair = [f32; 2];
fn run(x: f32, [b0, b1, b2, a1, a2]: [f32; 5], m: &mut Pair) -> f32 {
    let o = b0 * x + m[0];
    *m = [b1 * x - a1 * o + m[1], b2 * x - a2 * o];
    o
}

pub struct Shaped<S> {
    src: S, want: Tone, now: [f32; 3], coef: [[f32; 5]; 3], ear: [[f32; 5]; 2], mem: Vec<[Pair; 5]>,
    left: u32, auto: f32, goal: f32, mul: f32, top: f32, loud: Arc<Mutex<Loud>>, power: f32, count: u32,
    lim: Limit, ahead: usize, back: f32, out: VecDeque<f32>,
}
impl<S: Source> Shaped<S> {
    pub fn new(src: S, loud: Arc<Mutex<Loud>>) -> Self {
        let want = *TONE.lock().unwrap();
        let rate = src.sample_rate() as f32;
        // Bộ lọc tai người: bớt tiếng siêu trầm, thêm 4 dB phần trên 1,7 kHz
        let (sin, cos) = (TAU * 38.0 / rate).sin_cos();
        let al = sin;
        let hp = [(1.0 + cos) / 2.0, -(1.0 + cos), (1.0 + cos) / 2.0, -2.0 * cos, 1.0 - al].map(|v| v / (1.0 + al));
        let goal = if want.level { loud.lock().unwrap().gain() } else { 0.0 };
        let mut s = Shaped { mem: vec![[[0.0; 2]; 5]; src.channels().max(1) as usize], src, want, now: want.gains, coef: [[0.0; 5]; 3], ear: [shelf(false, 1680.0, 0.707, 4.0, rate), hp],
            left: BLOCK, auto: goal, goal, mul: 10f32.powf(goal / 20.0), top: top(), loud, power: 0.0, count: 0,
            lim: Limit { hold: 1.0, ..Default::default() }, ahead: (rate * 0.004) as usize + 1, back: 1.0 - (-1.0 / (0.15 * rate)).exp(), out: VecDeque::new() };
        s.tune();
        s
    }
    fn tune(&mut self) {
        let rate = self.src.sample_rate() as f32;
        for b in 0..3 { self.coef[b] = filter(b, self.now[b], rate); }
    }
    fn look(&mut self) {
        self.left = BLOCK;
        if let Ok(t) = TONE.try_lock() { self.want = *t; }
        if self.now != self.want.gains {
            // Đổi từ từ, mỗi lần tối đa 0,5 dB, để không nghe tiếng lách tách
            for b in 0..3 { self.now[b] += (self.want.gains[b] - self.now[b]).clamp(-0.5, 0.5); }
            self.tune();
        }
        // Chỉnh chậm (2 dB mỗi giây) để không nghe thấy tiếng to nhỏ theo từng đoạn nhạc
        let step = 2.0 * BLOCK as f32 / self.src.sample_rate() as f32;
        self.auto += (if self.want.level { self.goal } else { 0.0 } - self.auto).clamp(-step, step);
        self.mul = 10f32.powf(self.auto / 20.0);
        self.top = top();
    }
    /// Đọc và xử lý một khung (mỗi kênh một mẫu)
    fn frame(&mut self) -> bool {
        self.left -= 1;
        if self.left == 0 { self.look(); }
        let (mut peak, n) = (0f32, self.mem.len());
        for ch in 0..n {
            let x = match self.src.next() { Some(x) => x, None if ch == 0 => return false, None => 0.0 };
            let m = &mut self.mem[ch];
            let e = run(run(x, self.ear[0], &mut m[3]), self.ear[1], &mut m[4]);
            self.power += e * e;
            let mut y = x;
            for b in 0..3 {
                if self.now[b] == 0.0 { m[b] = [0.0; 2]; } else { y = run(y, self.coef[b], &mut m[b]); }
            }
            y *= self.mul;
            peak = peak.max(y.abs());
            self.lim.buf.push_back(y);
        }
        self.count += 1;
        if self.count as f32 >= 0.4 * self.src.sample_rate() as f32 {
            let mut l = self.loud.lock().unwrap();
            l.add(self.power / self.count as f32);
            self.goal = l.gain();
            (self.power, self.count) = (0.0, 0);
        }
        self.push(if peak > self.top { self.top / peak } else { 1.0 });
        true
    }
    /// Đưa mức hạ của khung mới vào, khung cũ nhất đủ `ahead` thì ra
    fn push(&mut self, g: f32) {
        let (l, n) = (&mut self.lim, self.ahead);
        while l.low.back().is_some_and(|b| b.1 >= g) { l.low.pop_back(); }
        l.low.push_back((l.t, g));
        if l.low[0].0 + n as u64 <= l.t { l.low.pop_front(); }
        l.t += 1;
        l.hold = l.low[0].1.min(l.hold + (1.0 - l.hold) * self.back);
        l.ease.push_back(l.hold);
        l.sum += l.hold as f64;
        if l.ease.len() < n { return }
        let k = if l.sum > n as f64 - 1e-6 { 1.0 } else { (l.sum / n as f64) as f32 };
        l.sum -= l.ease.pop_front().unwrap() as f64;
        for _ in 0..self.mem.len() { if let Some(y) = l.buf.pop_front() { self.out.push_back(y * k); } }
    }
}
impl<S: Source> Iterator for Shaped<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        while self.out.is_empty() {
            if self.frame() { continue }
            if self.lim.buf.is_empty() { return None } // hết bài, đẩy nốt phần đang giữ lại
            self.push(1.0);
        }
        self.out.pop_front()
    }
}
impl<S: Source> Source for Shaped<S> {
    fn current_span_len(&self) -> Option<usize> { None } // số kênh và tần số không đổi trong một bài
    fn channels(&self) -> ChannelCount { self.src.channels() }
    fn sample_rate(&self) -> SampleRate { self.src.sample_rate() }
    fn total_duration(&self) -> Option<Duration> { self.src.total_duration() }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rodio::buffer::SamplesBuffer;
    fn wave(hz: f32, vol: f32, secs: usize) -> Vec<f32> { (0..44100 * secs).flat_map(|i| [vol * (TAU * hz * i as f32 / 44100.0).sin(); 2]).collect() }
    fn shaped(x: &[f32], t: Tone, vol: f32) -> Vec<f32> {
        set(t);
        volume(vol);
        let y: Vec<f32> = Shaped::new(SamplesBuffer::new(2, 44100, x.to_vec()), Default::default()).collect();
        assert_eq!(x.len(), y.len());
        let peak = y.iter().fold(0f32, |m, s| m.max(s.abs())) * vol;
        assert!(peak <= 0.981, "vượt trần: {peak}");
        y
    }
    fn rms(v: &[f32]) -> f32 { (v.iter().map(|s| s * s).sum::<f32>() / v.len() as f32).sqrt() }
    /// Âm lượng (dB) sau khi qua bộ lọc so với trước, đo ở giây cuối
    fn change(hz: f32, vol: f32, secs: usize, t: Tone) -> f32 {
        let x = wave(hz, vol, secs);
        let y = shaped(&x, t, 0.4);
        20.0 * (rms(&y[y.len() - 88200..]) / rms(&x[x.len() - 88200..])).log10()
    }
    #[test]
    fn tone_and_level() {
        let eq = |a, b, c| Tone { gains: [a, b, c], level: false };
        let near = |a: f32, b: f32| assert!((a - b).abs() < 0.8, "{a} khác {b}");
        // Không chỉnh gì thì tiếng giữ nguyên từng mẫu
        let x = wave(1000.0, 0.9, 1);
        assert!(shaped(&x, eq(0.0, 0.0, 0.0), 1.0) == x);
        // Tăng trầm 6 dB: trầm to lên, phần còn lại KHÔNG nhỏ đi
        near(change(40.0, 0.5, 2, eq(6.0, 0.0, 0.0)), 6.0);
        near(change(5000.0, 0.5, 2, eq(6.0, 0.0, 0.0)), 0.0);
        near(change(1500.0, 0.5, 2, eq(0.0, 6.0, 0.0)), 6.0);
        near(change(15000.0, 0.5, 2, eq(0.0, 0.0, 6.0)), 6.0);
        near(change(40.0, 0.5, 2, eq(-6.0, 0.0, 0.0)), -6.0);
        near(change(15000.0, 0.5, 2, eq(0.0, 0.0, -6.0)), -6.0);
        near(change(100.0, 0.5, 2, eq(0.0, 0.0, -6.0)), 0.0);
        near(change(1500.0, 0.5, 2, eq(0.0, -6.0, 0.0)), -6.0);
        // Hết cỡ ở âm lượng tối đa vẫn không vượt trần (kiểm trong shaped)
        shaped(&wave(60.0, 0.95, 2), eq(12.0, 12.0, 12.0), 1.0);
        // Cân bằng: sine 1 kHz biên độ v có độ to 20·log10(v) LUFS
        let lv = Tone { gains: [0.0; 3], level: true };
        near(change(1000.0, 0.9, 40, lv), -4.0);
        near(change(1000.0, 0.355, 40, lv), 0.0);
        near(change(1000.0, 0.2, 40, lv), 5.0);
        near(change(1000.0, 0.02, 40, lv), 9.0);
        set(Tone::default());
        volume(1.0);
    }
}
