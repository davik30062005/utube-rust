//! Chỉnh âm sắc (trầm, giữa, cao) và cân bằng âm lượng giữa các bài, áp dụng ngay khi đang phát.
use rodio::{ChannelCount, SampleRate, Source};
use std::{f32::consts::TAU, sync::Mutex, time::Duration};

/// Ba mức tính bằng dB
#[derive(Clone, Copy, PartialEq, Default)]
pub struct Tone { pub gains: [f32; 3], pub level: bool }
static TONE: Mutex<Tone> = Mutex::new(Tone { gains: [0.0; 3], level: false });
pub fn set(t: Tone) { *TONE.lock().unwrap() = t; }

const BLOCK: u32 = 256; // số khung giữa hai lần xem lại cài đặt
const LOUD: f32 = 0.14; // âm lượng trung bình muốn đạt, khoảng -17 dB

/// Bộ lọc bậc hai (công thức RBJ): 0 = trầm dưới 120 Hz, 1 = giữa quanh 1,5 kHz, 2 = cao trên 6 kHz
fn filter(band: usize, db: f32, rate: f32) -> [f32; 5] {
    let a = 10f32.powf(db / 40.0);
    let (f, q) = [(120.0, 0.707), (1500.0, 0.7), (6000.0, 0.707)][band];
    let (sin, cos) = (TAU * (f / rate).min(0.45)).sin_cos();
    let al = sin / (2.0 * q);
    let (b0, b1, b2, a0, a1, a2) = if band == 1 {
        (1.0 + al * a, -2.0 * cos, 1.0 - al * a, 1.0 + al / a, -2.0 * cos, 1.0 - al / a)
    } else {
        let c = if band == 0 { cos } else { -cos }; // tần số cao là tần số trầm soi gương
        let r = 2.0 * a.sqrt() * al;
        let (b1, a1) = (2.0 * a * ((a - 1.0) - (a + 1.0) * c), -2.0 * ((a - 1.0) + (a + 1.0) * c));
        let s = if band == 0 { 1.0 } else { -1.0 };
        (a * ((a + 1.0) - (a - 1.0) * c + r), s * b1, a * ((a + 1.0) - (a - 1.0) * c - r), (a + 1.0) + (a - 1.0) * c + r, s * a1, (a + 1.0) + (a - 1.0) * c - r)
    };
    [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
}

pub struct Shaped<S> {
    src: S, want: Tone, now: [f32; 3], coef: [[f32; 5]; 3], mem: Vec<[[f32; 2]; 3]>,
    ch: usize, left: u32, pre: f32, power: f32, auto: f32,
}
impl<S: Source> Shaped<S> {
    pub fn new(src: S) -> Self {
        let want = *TONE.lock().unwrap();
        let mut s = Shaped { mem: vec![[[0.0; 2]; 3]; src.channels().max(1) as usize], src, want, now: want.gains, coef: [[0.0; 5]; 3], ch: 0, left: BLOCK, pre: 1.0, power: LOUD * LOUD, auto: 1.0 };
        s.tune();
        s
    }
    fn tune(&mut self) {
        let rate = self.src.sample_rate() as f32;
        for b in 0..3 { self.coef[b] = filter(b, self.now[b], rate); }
        // Tăng dải nào thì hạ chung bấy nhiêu để không bị rè
        self.pre = 10f32.powf(-self.now.iter().fold(0f32, |m, g| m.max(*g)) / 20.0);
    }
    fn look(&mut self) {
        self.left = BLOCK;
        if let Ok(t) = TONE.try_lock() { self.want = *t; }
        if self.now != self.want.gains {
            // Đổi từ từ, mỗi lần tối đa 0,5 dB, để không nghe tiếng lách tách
            for b in 0..3 { self.now[b] += (self.want.gains[b] - self.now[b]).clamp(-0.5, 0.5); }
            self.tune();
        }
        let goal = if self.want.level { (LOUD / self.power.sqrt()).clamp(0.35, 2.0) } else { 1.0 };
        self.auto += (goal - self.auto) * 0.01;
        if !self.want.level && (self.auto - 1.0).abs() < 0.001 { self.auto = 1.0; }
    }
}
impl<S: Source> Iterator for Shaped<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        let x = self.src.next()?;
        if self.ch == 0 { self.left -= 1; if self.left == 0 { self.look(); } }
        let ch = self.ch;
        self.ch = (ch + 1) % self.mem.len();
        // Đoạn gần như im lặng không tính, nếu không thì chỗ lặng sẽ bị kéo to lên
        if x.abs() > 0.003 { self.power += (x * x - self.power) / (3.0 * self.src.sample_rate() as f32 * self.mem.len() as f32); }
        if self.now == [0.0; 3] && self.auto == 1.0 { return Some(x) }
        let mut y = x;
        for b in 0..3 {
            if self.now[b] == 0.0 { self.mem[ch][b] = [0.0; 2]; continue }
            let ([b0, b1, b2, a1, a2], m) = (self.coef[b], &mut self.mem[ch][b]);
            let o = b0 * y + m[0];
            *m = [b1 * y - a1 * o + m[1], b2 * y - a2 * o];
            y = o;
        }
        y *= self.pre * self.auto;
        let peak = y.abs();
        Some(if peak > 0.9 { y.signum() * (0.9 + 0.1 * ((peak - 0.9) * 10.0).tanh()) } else { y })
    }
    fn size_hint(&self) -> (usize, Option<usize>) { self.src.size_hint() }
}
impl<S: Source> Source for Shaped<S> {
    fn current_span_len(&self) -> Option<usize> { self.src.current_span_len() }
    fn channels(&self) -> ChannelCount { self.src.channels() }
    fn sample_rate(&self) -> SampleRate { self.src.sample_rate() }
    fn total_duration(&self) -> Option<Duration> { self.src.total_duration() }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rodio::buffer::SamplesBuffer;
    /// Âm lượng (dB) sau khi qua bộ lọc so với trước, đo ở giây cuối
    fn change(hz: f32, vol: f32, secs: usize, t: Tone) -> f32 {
        set(t);
        let x: Vec<f32> = (0..44100 * secs).flat_map(|i| [vol * (TAU * hz * i as f32 / 44100.0).sin(); 2]).collect();
        let rms = |v: &[f32]| (v[v.len() - 88200..].iter().map(|s| s * s).sum::<f32>() / 88200.0).sqrt();
        let y: Vec<f32> = Shaped::new(SamplesBuffer::new(2, 44100, x.clone())).collect();
        assert_eq!(x.len(), y.len());
        assert!(y.iter().all(|s| s.abs() <= 1.0));
        20.0 * (rms(&y) / rms(&x)).log10()
    }
    #[test]
    fn tone_and_level() {
        let eq = |a, b, c| Tone { gains: [a, b, c], level: false };
        let near = |a: f32, b: f32| assert!((a - b).abs() < 0.8, "{a} khác {b}");
        near(change(1000.0, 0.5, 2, eq(0.0, 0.0, 0.0)), 0.0);
        // Tăng trầm 6 dB: phần trầm giữ nguyên, phần còn lại hạ 6 dB
        near(change(40.0, 0.5, 2, eq(6.0, 0.0, 0.0)), 0.0);
        near(change(5000.0, 0.5, 2, eq(6.0, 0.0, 0.0)), -6.0);
        near(change(40.0, 0.5, 2, eq(-6.0, 0.0, 0.0)), -6.0);
        near(change(15000.0, 0.5, 2, eq(0.0, 0.0, -6.0)), -6.0);
        near(change(100.0, 0.5, 2, eq(0.0, 0.0, -6.0)), 0.0);
        near(change(1500.0, 0.5, 2, eq(0.0, -6.0, 0.0)), -6.0);
        // Cân bằng: bài to được hạ, bài nhỏ được nâng
        let lv = Tone { gains: [0.0; 3], level: true };
        near(change(1000.0, 0.8, 20, lv), -9.1); // hạ tối đa tới mức này
        near(change(1000.0, 0.12, 20, lv), 4.4);
        set(Tone::default());
    }
}
