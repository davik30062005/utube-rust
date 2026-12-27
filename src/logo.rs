//! Logo vẽ bằng công thức: chữ U hình bánh răng màu đồng gỉ, ôm nút phát.
//! build.rs dùng chung file này để tạo icon cho file .exe.
fn segment(p: (f32, f32), a: (f32, f32), b: (f32, f32)) -> f32 {
    let (d, q) = ((b.0 - a.0, b.1 - a.1), (p.0 - a.0, p.1 - a.1));
    let t = ((q.0 * d.0 + q.1 * d.1) / (d.0 * d.0 + d.1 * d.1)).clamp(0.0, 1.0);
    ((q.0 - d.0 * t).powi(2) + (q.1 - d.1 * t).powi(2)).sqrt()
}
fn mix(a: [f32; 3], b: [f32; 3], t: f32) -> [f32; 3] { [0, 1, 2].map(|i| a[i] + (b[i] - a[i]) * t.clamp(0.0, 1.0)) }

/// Màu (RGBA 0..1) tại một điểm trong ô vuông đơn vị
fn color(x: f32, y: f32) -> [f32; 4] {
    let r = 0.23;
    let (dx, dy) = (((x - 0.5).abs() - (0.5 - r)).max(0.0), ((y - 0.5).abs() - (0.5 - r)).max(0.0));
    if (dx * dx + dy * dy).sqrt() > r { return [0.0; 4] }
    let mut c = mix([0.22, 0.12, 0.09], [0.07, 0.045, 0.05], y);

    const CY: f32 = 0.50;
    let u = if y < CY { segment((x, y), (0.26, 0.23), (0.26, CY)).min(segment((x, y), (0.74, 0.23), (0.74, CY))) }
        else { (((x - 0.5).powi(2) + (y - CY).powi(2)).sqrt() - 0.24).abs() } - 0.058;
    let teeth = (0..7).map(|i| {
        let (s, k) = (i as f32 * 30.0).to_radians().sin_cos();
        segment((x, y), (0.5 + 0.28 * k, CY + 0.28 * s), (0.5 + 0.325 * k, CY + 0.325 * s)) - 0.03
    }).fold(f32::MAX, f32::min);
    if u.min(teeth) < 0.0 { c = mix([1.0, 0.66, 0.36], [0.78, 0.27, 0.13], (y - 0.15) / 0.7); }

    let (a, b, t) = ((0.435, 0.325), (0.435, 0.575), (0.645, 0.45));
    let side = |p: (f32, f32), q: (f32, f32)| (q.0 - p.0) * (y - p.1) - (q.1 - p.1) * (x - p.0);
    let inside = side(a, t) > 0.0 && side(t, b) > 0.0 && side(b, a) > 0.0;
    let edge = segment((x, y), a, b).min(segment((x, y), b, t)).min(segment((x, y), t, a));
    if inside || edge < 0.018 { c = [1.0, 0.95, 0.88]; }
    [c[0], c[1], c[2], 1.0]
}

pub fn render(size: u32) -> Vec<u8> {
    const N: u32 = 4; // khử răng cưa 4x4
    let mut out = Vec::with_capacity((size * size * 4) as usize);
    for i in 0..size * size {
        let mut s = [0f32; 4];
        for k in 0..N * N {
            let x = ((i % size) as f32 + ((k % N) as f32 + 0.5) / N as f32) / size as f32;
            let y = ((i / size) as f32 + ((k / N) as f32 + 0.5) / N as f32) / size as f32;
            let c = color(x, y);
            for j in 0..3 { s[j] += c[j] * c[3]; }
            s[3] += c[3];
        }
        let a = s[3].max(1e-6);
        out.extend([s[0] / a, s[1] / a, s[2] / a, s[3] / (N * N) as f32].map(|v| (v * 255.0).round() as u8));
    }
    out
}
