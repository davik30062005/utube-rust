//! Hình video trong cửa sổ app, dùng AVFoundation có sẵn của macOS.
//! Tiếng do app tự phát, ở đây chỉ có hình và hình chạy theo đồng hồ của tiếng.
#![allow(deprecated)] // các hàm thay thế chỉ có từ macOS 14, app chạy từ macOS 11
use crate::mp4::{self, Frame, Head};
use objc2::{define_class, msg_send, rc::Retained, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::{NSView, NSWindowOrderingMode};
use objc2_av_foundation::{AVLayerVideoGravityResizeAspect, AVQueuedSampleBufferRenderingStatus, AVSampleBufferDisplayLayer};
use objc2_core_foundation::{kCFBooleanTrue, CFMutableDictionary, CFRetained, CFString, CGPoint, CGRect, CGSize};
use objc2_core_media::*;
use objc2_foundation::NSObjectProtocol;
use objc2_quartz_core::CATransaction;
use std::{cell::{Cell, RefCell}, ffi::c_void, io::Read, ptr::{null, null_mut, NonNull}, sync::mpsc::{sync_channel, Receiver, TryRecvError}};

define_class!(
    /// Khung chứa hình: chuột xuyên qua xuống app
    #[unsafe(super(NSView))]
    #[thread_kind = MainThreadOnly]
    #[name = "UtubeVideo"]
    struct Pane;
    unsafe impl NSObjectProtocol for Pane {}
    impl Pane {
        #[unsafe(method(hitTest:))]
        fn hit_test(&self, _: CGPoint) -> *mut NSView { null_mut() }
    }
);

enum Msg { Head(Head), Frame(Frame), Fail(String) }

const AHEAD: usize = 120; // số khung trữ sẵn, khoảng 2 tới 4 giây

pub struct Video {
    parent: Retained<NSView>,
    pane: Retained<Pane>,
    layer: Retained<AVSampleBufferDisplayLayer>,
    clock: CFRetained<CMTimebase>,
    rx: Receiver<Msg>,
    head: RefCell<Option<(CFRetained<CMFormatDescription>, i32)>>,
    error: RefCell<Option<String>>,
    start: f64,
    fed: Cell<u32>, // số khung nhìn thấy được đã đưa cho macOS
    done: Cell<bool>, // đã đọc hết file
    area: (i32, i32, i32, i32),
    rate: Cell<f64>,
}

fn ok(code: i32, what: &str) -> Result<(), String> { if code == 0 { Ok(()) } else { Err(format!("{what} (lỗi {code})")) } }

fn describe(h: &Head) -> Result<CFRetained<CMFormatDescription>, String> {
    let ptrs: Vec<NonNull<u8>> = h.params.iter().map(|p| NonNull::from(&p[..]).cast()).collect();
    let sizes: Vec<usize> = h.params.iter().map(Vec::len).collect();
    let mut out: *const CMFormatDescription = null();
    unsafe {
        ok(CMVideoFormatDescriptionCreateFromH264ParameterSets(None, ptrs.len(), NonNull::from(&ptrs[..]).cast(), NonNull::from(&sizes[..]).cast(), h.nal, NonNull::from(&mut out)),
            "macOS không mở được định dạng video này")?;
        Ok(CFRetained::from_raw(NonNull::new(out as *mut _).ok_or("macOS không mở được định dạng video này")?))
    }
}

/// Gói một khung thành CMSampleBuffer. `show` = false: chỉ giải mã để làm nền cho khung sau.
fn sample(f: &Frame, desc: &CMFormatDescription, scale: i32, show: bool) -> Result<CFRetained<CMSampleBuffer>, String> {
    let what = "Không đọc được khung hình";
    unsafe {
        let mut b: *mut CMBlockBuffer = null_mut();
        ok(CMBlockBuffer::create_with_memory_block(None, null_mut(), f.data.len(), None, null(), 0, f.data.len(), kCMBlockBufferAssureMemoryNowFlag, NonNull::from(&mut b)), what)?;
        let b = CFRetained::from_raw(NonNull::new(b).ok_or(what)?);
        ok(CMBlockBuffer::replace_data_bytes(NonNull::from(&f.data[..]).cast::<c_void>(), &b, 0, f.data.len()), what)?;
        let t = |v| CMTime::new(v, scale);
        let timing = CMSampleTimingInfo { duration: t(f.dur), presentationTimeStamp: t(f.pts), decodeTimeStamp: t(f.dts) };
        let (size, mut s) = (f.data.len(), null_mut());
        ok(CMSampleBuffer::create_ready(None, Some(&b), Some(desc), 1, 1, &timing, 1, &size, NonNull::from(&mut s)), what)?;
        let s = CFRetained::from_raw(NonNull::new(s).ok_or(what)?);
        if let Some(a) = s.sample_attachments_array(true).filter(|a| a.count() > 0) {
            let d = &*(a.value_at_index(0) as *const CFMutableDictionary);
            let yes = kCFBooleanTrue.ok_or(what)? as *const _ as *const c_void;
            let set = |k: &CFString| CFMutableDictionary::set_value(Some(d), k as *const _ as *const c_void, yes);
            if !f.key { set(kCMSampleAttachmentKey_NotSync); }
            if !show { set(kCMSampleAttachmentKey_DoNotDisplay); }
        }
        Ok(s)
    }
}

impl Video {
    /// Gọi trên luồng giao diện. `parent` là NSView của app. Bắt đầu ở giây `start`, đứng yên nếu không `playing`.
    pub fn new(parent: isize, src: impl Read + Send + 'static, _len: u64, start: f64, playing: bool) -> Result<Video, String> {
        let main = MainThreadMarker::new().ok_or("Không ở luồng giao diện")?;
        let parent = unsafe { Retained::retain(parent as *mut NSView) }.ok_or("Không tìm thấy cửa sổ app")?;
        let (tx, rx) = sync_channel(AHEAD);
        std::thread::spawn(move || {
            let r = mp4::read(src, |h| tx.send(Msg::Head(h)).is_ok(), |f| tx.send(Msg::Frame(f)).is_ok());
            if let Err(e) = r { let _ = tx.send(Msg::Fail(format!("Lỗi đọc video: {e}"))); }
        });
        unsafe {
            let mut c: *mut CMTimebase = null_mut();
            ok(CMTimebase::create_with_master_clock(None, &CMClock::host_time_clock(), NonNull::from(&mut c)), "Không tạo được đồng hồ video")?;
            let clock = CFRetained::from_raw(NonNull::new(c).ok_or("Không tạo được đồng hồ video")?);
            clock.set_time(CMTime::with_seconds(start, 90_000));
            clock.set_rate(playing as u8 as f64);
            let layer = AVSampleBufferDisplayLayer::new();
            layer.setControlTimebase(Some(&clock));
            if let Some(g) = AVLayerVideoGravityResizeAspect { layer.setVideoGravity(g); }
            let pane: Retained<Pane> = msg_send![Pane::alloc(main), init];
            pane.setLayer(Some(&layer)); // đặt lớp trước rồi mới bật: lớp này do app giữ, macOS không tự thay
            pane.setWantsLayer(true);
            Ok(Video { parent, pane, layer, clock, rx, head: RefCell::new(None), error: RefCell::new(None), start, fed: Cell::new(0), done: Cell::new(false),
                area: (0, 0, 0, 0), rate: Cell::new(playing as u8 as f64) })
        }
    }

    /// Đưa các khung đã tải cho macOS, vừa đủ nó cần
    fn pump(&self) {
        // Lúc mới mở phải đưa hết từ khung gốc tới chỗ cần xem, dù macOS báo đã đủ
        while self.error.borrow().is_none() && (!self.enough() || unsafe { self.layer.isReadyForMoreMediaData() }) {
            let r = match self.rx.try_recv() {
                Ok(Msg::Head(h)) => describe(&h).map(|d| { self.head.replace(Some((d, h.scale))); }),
                Ok(Msg::Frame(f)) => {
                    let head = self.head.borrow();
                    let Some((desc, scale)) = &*head else { return };
                    let show = (f.pts + f.dur) as f64 / *scale as f64 > self.start;
                    sample(&f, desc, *scale, show).map(|s| { unsafe { self.layer.enqueueSampleBuffer(&s) }; self.fed.set(self.fed.get() + show as u32); })
                }
                Ok(Msg::Fail(e)) => Err(e),
                Err(TryRecvError::Empty) => return,
                Err(TryRecvError::Disconnected) => { self.done.set(true); return }
            };
            if let Err(e) = r { self.error.replace(Some(e)); }
        }
    }
    /// Khung hiện ra có thể nằm sau vài khung khác trong file, nên phải có dư vài khung
    fn enough(&self) -> bool { self.fed.get() >= 8 }

    /// Vùng đặt hình, tính bằng pixel thật trong cửa sổ app. Hình tự giữ tỉ lệ. Không đổi gì thì gần như miễn phí.
    pub fn place(&mut self, x: i32, y: i32, w: i32, h: i32) {
        self.pump();
        if self.area == (x, y, w, h) { return }
        self.area = (x, y, w, h);
        let k = self.parent.window().map_or(1.0, |w| w.backingScaleFactor());
        let [x, y, w, h] = [x, y, w, h].map(|v| v as f64 / k);
        let y = if self.parent.isFlipped() { y } else { self.parent.bounds().size.height - y - h };
        CATransaction::begin();
        CATransaction::setDisableActions(true); // không trượt dần tới chỗ mới
        self.pane.setFrame(CGRect::new(CGPoint::new(x, y), CGSize::new(w, h)));
        if unsafe { self.pane.superview() }.is_none() { self.parent.addSubview_positioned_relativeTo(&self.pane, NSWindowOrderingMode::Above, None); }
        CATransaction::commit();
    }

    /// Gọi khoảng 0,5 giây một lần với vị trí của tiếng: lệch ít thì chỉnh tốc độ, lệch nhiều thì đặt lại đồng hồ.
    pub fn sync(&mut self, audio_pos: f64, playing: bool) {
        let drift = audio_pos - self.time();
        let mut rate = playing as u8 as f64;
        if drift.abs() > 0.4 { unsafe { self.clock.set_time(CMTime::with_seconds(audio_pos.max(0.0), 90_000)); } }
        else if playing && (drift.abs() > 0.06 || ((self.rate.get() - 1.0) * drift > 0.0 && self.rate.get() > 0.0 && drift.abs() > 0.02)) { rate = if drift > 0.0 { 1.05 } else { 0.95 }; }
        if rate != self.rate.get() { unsafe { self.clock.set_rate(rate); } self.rate.set(rate); }
    }

    pub fn pause(&self) { self.rate.set(0.0); unsafe { self.clock.set_rate(0.0); } }
    /// Đã có khung hình đầu tiên
    pub fn ready(&self) -> bool { self.pump(); self.enough() || self.done.get() }
    /// Lý do, nếu phát hỏng
    pub fn error(&self) -> Option<String> {
        if let Some(e) = &*self.error.borrow() { return Some(e.clone()) }
        unsafe {
            if self.layer.status() != AVQueuedSampleBufferRenderingStatus::Failed { return None }
            Some(format!("Không giải mã được video: {}", self.layer.error().map_or("không rõ".into(), |e| e.localizedDescription().to_string())))
        }
    }
    /// Vị trí của hình
    pub fn time(&self) -> f64 { unsafe { self.clock.time().seconds() } }
}

impl Drop for Video {
    fn drop(&mut self) {
        self.pane.removeFromSuperview();
        unsafe { self.layer.flushAndRemoveImage(); }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    /// File thử trong biến VIDEO (h264 phân mảnh, dài 12 giây): macOS phải nhận khung, chạy đúng giờ và không báo lỗi.
    /// Thử được ở mọi luồng, vì bài thử của Rust không chạy trên luồng giao diện.
    #[test]
    fn decodes() {
        let Ok(path) = std::env::var("VIDEO") else { return };
        let (mut head, mut frames) = (None, vec![]);
        mp4::read(std::fs::File::open(path).unwrap(), |h| { head = Some(h); true }, |f| { frames.push(f); true }).unwrap();
        let head = head.unwrap();
        assert_eq!((frames.len(), frames.iter().filter(|f| f.key).count() > 1), (360, true));
        let desc = describe(&head).unwrap();
        for (i, f) in frames.iter().enumerate() {
            let s = sample(f, &desc, head.scale, i > 5).unwrap();
            assert_eq!(unsafe { s.total_sample_size() }, f.data.len());
            assert!((unsafe { s.presentation_time_stamp().seconds() } - f.pts as f64 / head.scale as f64).abs() < 1e-6);
        }
    }
}
