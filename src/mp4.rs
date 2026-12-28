//! Tách từng khung hình H.264 ra khỏi file MP4 phân mảnh của YouTube, đọc tuần tự từ đầu tới cuối.
use std::{collections::HashMap, io::{self, Read}};

/// Thông tin của luồng hình: số nhịp mỗi giây, bộ tham số H.264 (SPS, PPS), số byte ghi độ dài mỗi NAL
#[derive(Clone, Debug, PartialEq)]
pub struct Head { pub scale: i32, pub params: Vec<Vec<u8>>, pub nal: i32 }
/// Một khung hình. Thời gian tính bằng nhịp của `Head::scale`.
pub struct Frame { pub data: Vec<u8>, pub pts: i64, pub dts: i64, pub dur: i64, pub key: bool }

struct Track { head: Head, shift: i64, id: u32, dur: u32, size: u32, flags: u32 }

/// Đọc số ở đầu lát cắt rồi bỏ phần đã đọc đi
struct Cut<'a>(&'a [u8]);
impl<'a> Cut<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> { let (a, b) = self.0.split_at_checked(n)?; self.0 = b; Some(a) }
    fn num(&mut self, n: usize) -> Option<u64> { Some(self.take(n)?.iter().fold(0, |a, &b| a << 8 | b as u64)) }
    fn u32(&mut self) -> Option<u32> { Some(self.num(4)? as u32) }
}

/// Ruột các hộp con tên `name` nằm liền nhau trong `b`
fn all<'a>(b: &'a [u8], name: &'static [u8; 4]) -> impl Iterator<Item = &'a [u8]> {
    let mut c = Cut(b);
    std::iter::from_fn(move || {
        let size = c.u32()? as usize;
        let n = c.take(4)?;
        Some((n, c.take(size.checked_sub(8)?)?))
    }).filter(move |x| x.0 == name).map(|x| x.1)
}
fn one<'a>(b: &'a [u8], name: &'static [u8; 4]) -> Option<&'a [u8]> { all(b, name).next() }

fn track(moov: &[u8]) -> Option<Track> {
    all(moov, b"trak").find_map(|trak| {
        let mdia = one(trak, b"mdia")?;
        let stsd = one(one(one(mdia, b"minf")?, b"stbl")?, b"stsd")?;
        // Mục mô tả hình có 78 byte cố định rồi mới tới các hộp con
        let mut c = Cut(one(one(stsd.get(8..)?, b"avc1")?.get(78..)?, b"avcC")?);
        c.take(4)?;
        let nal = (c.num(1)? & 3) as i32 + 1;
        let mut params = vec![];
        for mask in [0x1f, 0xff] {
            for _ in 0..c.num(1)? & mask { let n = c.num(2)? as usize; params.push(c.take(n)?.to_vec()); }
        }
        if params.len() < 2 { return None }
        let wide = |b: &[u8]| if b.first() == Some(&1) { 8 } else { 4 };
        let tkhd = one(trak, b"tkhd")?;
        let id = Cut(tkhd.get(4 + 2 * wide(tkhd)..)?).u32()?;
        let mdhd = one(mdia, b"mdhd")?;
        let scale = i32::try_from(Cut(mdhd.get(4 + 2 * wide(mdhd)..)?).u32()?).ok().filter(|&s| s > 0)?;
        // "Edit list" cho biết giây 0 của video nằm ở nhịp nào
        let shift = one(trak, b"edts").and_then(|e| one(e, b"elst")).and_then(|e| {
            let (w, mut c) = (wide(e), Cut(e.get(4..)?));
            for _ in 0..c.u32()? {
                c.take(w)?;
                let at = c.num(w)?;
                let at = if w == 8 { at as i64 } else { at as u32 as i32 as i64 };
                c.take(4)?;
                if at >= 0 { return Some(at) }
            }
            None
        }).unwrap_or(0);
        let trex = one(moov, b"mvex").and_then(|m| all(m, b"trex").find(|t| t.get(4..8) == Some(&id.to_be_bytes())));
        let def = |i: usize| trex.and_then(|t| Cut(t.get(8 + i * 4..)?).u32()).unwrap_or(0);
        Some(Track { head: Head { scale, params, nal }, shift, id, dur: def(1), size: def(2), flags: def(3) })
    })
}

/// Các khung hình khai báo trong một `moof`: (vị trí tính từ đầu moof, độ dài, khung hình chưa có dữ liệu)
fn plan(moof: &[u8], t: &Track, next: &mut HashMap<u32, i64>) -> Option<Vec<(usize, usize, Frame)>> {
    let mut out = vec![];
    for traf in all(moof, b"traf") {
        let mut c = Cut(one(traf, b"tfhd")?);
        let f = c.u32()?;
        if c.u32()? != t.id { continue }
        if f & 1 != 0 { return None } // vị trí tuyệt đối: YouTube không dùng
        if f & 2 != 0 { c.u32()?; }
        let dur = if f & 8 != 0 { c.u32()? } else { t.dur };
        let size = if f & 0x10 != 0 { c.u32()? } else { t.size };
        let flags = if f & 0x20 != 0 { c.u32()? } else { t.flags };
        let mut dts = match one(traf, b"tfdt") {
            Some(b) => { let mut c = Cut(b); let v = c.u32()? >> 24; c.num(if v == 1 { 8 } else { 4 })? as i64 }
            None => next.get(&t.id).copied().unwrap_or(0),
        };
        let mut at = 0usize;
        for trun in all(traf, b"trun") {
            let mut c = Cut(trun);
            let f = c.u32()?;
            let count = c.u32()?;
            if f & 1 != 0 { at = usize::try_from(c.u32()? as i32).ok()?; }
            let first = if f & 4 != 0 { Some(c.u32()?) } else { None };
            for i in 0..count {
                let dur = if f & 0x100 != 0 { c.u32()? } else { dur } as i64;
                let size = if f & 0x200 != 0 { c.u32()? } else { size } as usize;
                let own = if f & 0x400 != 0 { c.u32()? } else { flags };
                let flags = first.filter(|_| i == 0).unwrap_or(own);
                let late = if f & 0x800 != 0 { c.u32()? as i32 as i64 } else { 0 };
                out.push((at, size, Frame { data: vec![], pts: dts + late - t.shift, dts: dts - t.shift, dur, key: flags & 0x10000 == 0 }));
                at = at.checked_add(size)?;
                dts += dur;
            }
        }
        next.insert(t.id, dts);
    }
    Some(out)
}

fn bad(s: &str) -> io::Error { io::Error::new(io::ErrorKind::InvalidData, s) }

/// Đọc hết `src`. `head` được gọi một lần trước mọi `frame`. Hàm nào trả về false thì dừng.
pub fn read(mut src: impl Read, head: impl FnOnce(Head) -> bool, mut frame: impl FnMut(Frame) -> bool) -> io::Result<()> {
    const MOST: u64 = 64 << 20; // một hộp lớn hơn thế này là file hỏng
    let (mut head, mut info, mut next) = (Some(head), None, HashMap::new());
    let mut wait: Option<(usize, Vec<(usize, usize, Frame)>)> = None; // độ dài moof, và các khung đang chờ dữ liệu
    loop {
        let mut h = [0; 8];
        if src.read(&mut h[..1])? == 0 { return Ok(()) } // hết file đúng chỗ
        src.read_exact(&mut h[1..])?;
        let (mut size, mut used) = (u32::from_be_bytes([h[0], h[1], h[2], h[3]]) as u64, 8);
        if size == 1 { let mut w = [0; 8]; src.read_exact(&mut w)?; size = u64::from_be_bytes(w); used = 16; }
        let len = size.checked_sub(used).ok_or_else(|| bad("hộp MP4 sai độ dài"))?;
        let name = &h[4..];
        if !matches!(name, b"moov" | b"moof" | b"mdat") {
            if io::copy(&mut (&mut src).take(len), &mut io::sink())? < len { return Err(io::ErrorKind::UnexpectedEof.into()) }
            continue
        }
        if len > MOST { return Err(bad("hộp MP4 quá lớn")) }
        let mut b = vec![0; len as usize];
        src.read_exact(&mut b)?;
        match name {
            b"moov" => if let Some(f) = head.take() {
                let t = track(&b).ok_or_else(|| bad("không thấy hình H.264 trong file"))?;
                if !f(t.head.clone()) { return Ok(()) }
                info = Some(t);
            },
            b"moof" => {
                let t = info.as_ref().ok_or_else(|| bad("thiếu phần đầu file"))?;
                wait = Some((size as usize, plan(&b, t, &mut next).ok_or_else(|| bad("đoạn hình lỗi"))?));
            }
            _ => if let Some((moof, list)) = wait.take() {
                for (at, size, mut f) in list {
                    let from = at.checked_sub(moof + used as usize).ok_or_else(|| bad("vị trí khung hình sai"))?;
                    f.data = from.checked_add(size).and_then(|to| b.get(from..to)).ok_or_else(|| bad("vị trí khung hình sai"))?.to_vec();
                    if !frame(f) { return Ok(()) }
                }
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn bx(name: &[u8; 4], body: &[&[u8]]) -> Vec<u8> {
        let b = body.concat();
        [&(b.len() as u32 + 8).to_be_bytes()[..], name, &b].concat()
    }
    fn n(v: &[u32]) -> Vec<u8> { v.iter().flat_map(|x| x.to_be_bytes()).collect() }
    /// File nhỏ: hai khung, hiện lệch 2 nhịp so với lúc giải mã, "edit list" bù lại 2 nhịp
    fn file() -> Vec<u8> {
        let avcc = bx(b"avcC", &[&[1, 0x64, 0, 0x1f, 0xff, 0xe1, 0, 3, 7, 8, 9, 1, 0, 2, 5, 6]]);
        let stsd = bx(b"stsd", &[&n(&[0, 1]), &bx(b"avc1", &[&[0; 78], &avcc])]);
        let mdia = bx(b"mdia", &[&bx(b"mdhd", &[&n(&[0, 0, 0, 600, 0, 0])]), &bx(b"minf", &[&bx(b"stbl", &[&stsd])])]);
        let trak = bx(b"trak", &[&bx(b"tkhd", &[&n(&[0, 0, 0, 1])]), &bx(b"edts", &[&bx(b"elst", &[&n(&[0, 1, 0, 2, 0x10000])])]), &mdia]);
        let moov = bx(b"moov", &[&trak, &bx(b"mvex", &[&bx(b"trex", &[&n(&[0, 1, 1, 20, 0, 0x10000])])])]);
        let moof = |at: u32| bx(b"moof", &[&bx(b"traf", &[&bx(b"tfhd", &[&n(&[0x20000, 1])]), &bx(b"tfdt", &[&n(&[0, 6000])]),
            &bx(b"trun", &[&n(&[0xa05, 2, at, 0, 3, 2, 2, 22])])])]);
        let size = moof(0).len() as u32;
        [bx(b"ftyp", &[b"dash"]), moov, bx(b"sidx", &[&[0; 9]]), moof(size + 8), bx(b"mdat", &[b"abcde"])].concat()
    }
    #[test]
    fn splits_frames() {
        let (mut head, mut got) = (None, vec![]);
        read(&file()[..], |h| { head = Some(h); true }, |f| { got.push((f.data, f.pts, f.dts, f.dur, f.key)); true }).unwrap();
        assert_eq!(head, Some(Head { scale: 600, params: vec![vec![7, 8, 9], vec![5, 6]], nal: 4 }));
        assert_eq!(got, [(b"abc".to_vec(), 6000, 5998, 20, true), (b"de".to_vec(), 6040, 6018, 20, false)]);
    }
    /// File cụt hay hỏng thì báo lỗi hoặc dừng, không được sập
    #[test]
    fn survives_damage() {
        let f = file();
        for i in 0..f.len() {
            let _ = read(&f[..i], |_| true, |_| true);
            for v in [0, 1, 0x7f, 0xff] { let mut g = f.clone(); g[i] = v; let _ = read(&g[..], |_| true, |_| true); }
        }
        assert!(read(&f[..f.len() - 1], |_| true, |_| true).is_err());
    }
}
