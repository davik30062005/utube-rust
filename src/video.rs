//! Hình video trong cửa sổ app, dùng Media Foundation có sẵn của Windows.
//! Tiếng do app tự phát, ở đây chỉ có hình và hình chạy theo đồng hồ của tiếng.
use std::{ffi::c_void, io::{Read, Seek, SeekFrom}, ops::Range, sync::{atomic::{AtomicBool, Ordering::SeqCst}, Arc, Mutex, Once}, time::Instant};
use windows::{core::{w, Interface, BSTR}, Win32::{Graphics::Dwm::{DwmEnableBlurBehindWindow, DWM_BB_ENABLE, DWM_BLURBEHIND}, 
    Foundation::*, Graphics::{Direct3D::D3D_DRIVER_TYPE_HARDWARE, Direct3D11::*, Gdi::{GetStockObject, BLACK_BRUSH, HBRUSH}},
    Media::MediaFoundation::*, System::{Com::*, LibraryLoader::LoadLibraryW}, UI::WindowsAndMessaging::*,
}};
use windows_core::{implement, Ref, HRESULT};

trait Source: Read + Seek + Send {}
impl<T: Read + Seek + Send> Source for T {}

#[derive(Default)]
struct Status { ready: AtomicBool, dead: AtomicBool, error: Mutex<Option<String>>, seeked: Mutex<Option<Instant>> }
impl Status {
    fn fail(&self, e: String) { if !self.dead.load(SeqCst) { self.error.lock().unwrap().get_or_insert(e); } }
}

/// Các hộp MP4 con nằm liền nhau trong `b` (đầu file có thể bị cắt giữa chừng): (tên, vị trí ruột, ruột)
fn boxes(b: &[u8], at: usize) -> impl Iterator<Item = (&[u8], usize, &[u8])> {
    let mut p = 0;
    std::iter::from_fn(move || {
        let size = u32::from_be_bytes(b.get(p..p + 4)?.try_into().ok()?) as usize;
        let name = b.get(p + 4..p + 8)?;
        if size < 8 { return None }
        let (body, from) = (&b[p + 8..b.len().min(p + size)], at + p + 8);
        p += size;
        Some((name, from, body))
    })
}

/// File DASH của YouTube có "edit list" ghi sẵn độ dài; Media Foundation hiểu sai và coi như không có khung hình nào.
/// Trả về các chỗ cần ghi 0 (nghĩa là "tới hết file"). Chỉ sửa file phân mảnh.
fn edits(head: &[u8]) -> Vec<Range<u64>> {
    let mut out = Vec::new();
    let Some((_, at, moov)) = boxes(head, 0).find(|x| x.0 == b"moov") else { return out };
    if !boxes(moov, at).any(|x| x.0 == b"mvex") { return out }
    for (_, at, trak) in boxes(moov, at).filter(|x| x.0 == b"trak") {
        for (_, at, edts) in boxes(trak, at).filter(|x| x.0 == b"edts") {
            for (_, at, elst) in boxes(edts, at).filter(|x| x.0 == b"elst") {
                // ver+flags, số mục, rồi mỗi mục: độ dài, vị trí, tốc độ
                let (wide, step) = if elst.first() == Some(&1) { (8, 20) } else { (4, 12) };
                for i in 0..elst.len().saturating_sub(8) / step { out.push((at + 8 + i * step) as u64..(at + 8 + i * step + wide) as u64); }
            }
        }
    }
    out
}

/// Bọc nguồn đọc thành IStream. Vị trí để riêng nên Seek/Stat không bao giờ phải chờ một lệnh Read đang kẹt.
#[implement(IStream)]
struct Stream { src: Mutex<(Box<dyn Source>, Option<Vec<Range<u64>>>)>, pos: Mutex<u64>, len: u64, status: Arc<Status> }

impl ISequentialStream_Impl for Stream_Impl {
    fn Read(&self, pv: *mut c_void, cb: u32, pcbread: *mut u32) -> HRESULT {
        let out = unsafe { std::slice::from_raw_parts_mut(pv as *mut u8, cb as usize) };
        let at = *self.pos.lock().unwrap();
        let (mut n, mut hr) = (0, S_OK);
        {
            let (src, patch) = &mut *self.src.lock().unwrap();
            let mut r = Ok(());
            if patch.is_none() {
                let mut head = Vec::new();
                r = src.seek(SeekFrom::Start(0)).and_then(|_| (&mut *src).take(4096).read_to_end(&mut head)).map(|_| *patch = Some(edits(&head)));
            }
            r = r.and_then(|_| src.seek(SeekFrom::Start(at))).map(|_| ());
            while r.is_ok() && n < out.len() {
                if self.status.dead.load(SeqCst) { hr = E_ABORT; break }
                match src.read(&mut out[n..]) {
                    Ok(0) => break,
                    Ok(k) => n += k,
                    Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                    Err(e) => r = Err(e),
                }
            }
            for p in patch.iter().flatten() {
                let (a, b) = (p.start.max(at), p.end.min(at + n as u64));
                if a < b { out[(a - at) as usize..(b - at) as usize].fill(0); }
            }
            if let Err(e) = r { self.status.fail(format!("Lỗi đọc video: {e}")); hr = E_FAIL; }
        }
        *self.pos.lock().unwrap() = at + n as u64;
        if !pcbread.is_null() { unsafe { *pcbread = n as u32 } }
        hr
    }
    fn Write(&self, _: *const c_void, _: u32, _: *mut u32) -> HRESULT { E_NOTIMPL }
}

impl IStream_Impl for Stream_Impl {
    fn Seek(&self, by: i64, origin: STREAM_SEEK, new: *mut u64) -> windows::core::Result<()> {
        let mut pos = self.pos.lock().unwrap();
        let from = match origin { STREAM_SEEK_SET => 0, STREAM_SEEK_CUR => *pos, _ => self.len };
        *pos = from.checked_add_signed(by).ok_or(E_INVALIDARG)?;
        if !new.is_null() { unsafe { *new = *pos } }
        Ok(())
    }
    fn Stat(&self, st: *mut STATSTG, _: &STATFLAG) -> windows::core::Result<()> {
        if st.is_null() { return Err(E_POINTER.into()) }
        unsafe { st.write(STATSTG { r#type: STGTY_STREAM.0 as u32, cbSize: self.len, ..Default::default() }) }
        Ok(())
    }
    fn SetSize(&self, _: u64) -> windows::core::Result<()> { Err(E_NOTIMPL.into()) }
    fn CopyTo(&self, _: Ref<IStream>, _: u64, _: *mut u64, _: *mut u64) -> windows::core::Result<()> { Err(E_NOTIMPL.into()) }
    fn Commit(&self, _: &STGC) -> windows::core::Result<()> { Err(E_NOTIMPL.into()) }
    fn Revert(&self) -> windows::core::Result<()> { Err(E_NOTIMPL.into()) }
    fn LockRegion(&self, _: u64, _: u64, _: &LOCKTYPE) -> windows::core::Result<()> { Err(E_NOTIMPL.into()) }
    fn UnlockRegion(&self, _: u64, _: u64, _: u32) -> windows::core::Result<()> { Err(E_NOTIMPL.into()) }
    fn Clone(&self) -> windows::core::Result<IStream> { Err(E_NOTIMPL.into()) }
}

/// Sự kiện từ engine, gọi trên luồng của Media Foundation
#[implement(IMFMediaEngineNotify)]
struct Notify(Arc<Status>);
impl IMFMediaEngineNotify_Impl for Notify_Impl {
    fn EventNotify(&self, event: u32, p1: usize, p2: u32) -> windows::core::Result<()> {
        match MF_MEDIA_ENGINE_EVENT(event as i32) {
            MF_MEDIA_ENGINE_EVENT_FIRSTFRAMEREADY => self.0.ready.store(true, SeqCst),
            MF_MEDIA_ENGINE_EVENT_SEEKED => *self.0.seeked.lock().unwrap() = Some(Instant::now()),
            MF_MEDIA_ENGINE_EVENT_ERROR => self.0.fail(match p1 as i32 {
                2 => "Mất dữ liệu video giữa chừng".into(),
                3 => "Không giải mã được video".into(),
                4 => format!("Windows không mở được định dạng video này ({p2:#010x})"),
                c => format!("Không phát được video (lỗi {c}, {p2:#010x})"),
            }),
            _ => {}
        }
        Ok(())
    }
}

/// Cửa sổ con: chuột xuyên qua xuống app
unsafe extern "system" fn proc(h: HWND, m: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if m == WM_NCHITTEST { return LRESULT(HTTRANSPARENT as isize) }
    unsafe { DefWindowProcW(h, m, wp, lp) }
}

fn child(parent: HWND) -> windows::core::Result<HWND> {
    static CLASS: Once = Once::new();
    unsafe {
        CLASS.call_once(|| {
            let c = WNDCLASSW { lpfnWndProc: Some(proc), hbrBackground: HBRUSH(GetStockObject(BLACK_BRUSH).0), lpszClassName: w!("UtubeVideo"), ..Default::default() };
            RegisterClassW(&c);
        });
        // Phần cha tự vẽ không được đè lên video
        let style = GetWindowLongPtrW(parent, GWL_STYLE);
        if style & WS_CLIPCHILDREN.0 as isize == 0 { SetWindowLongPtrW(parent, GWL_STYLE, style | WS_CLIPCHILDREN.0 as isize); }
        CreateWindowExW(WS_EX_NOPARENTNOTIFY | WS_EX_NOACTIVATE, w!("UtubeVideo"), w!(""), WS_CHILD | WS_DISABLED | WS_CLIPSIBLINGS,
            0, 0, 0, 0, Some(parent), None, None, None)
    }
}

/// Thiết bị D3D11 để giải mã bằng GPU
fn gpu() -> windows::core::Result<IMFDXGIDeviceManager> {
    unsafe {
        let mut dev = None;
        D3D11CreateDevice(None, D3D_DRIVER_TYPE_HARDWARE, HMODULE::default(), D3D11_CREATE_DEVICE_VIDEO_SUPPORT | D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            None, D3D11_SDK_VERSION, Some(&mut dev), None, None)?;
        let dev = dev.ok_or(E_FAIL)?;
        let _ = dev.cast::<ID3D11Multithread>()?.SetMultithreadProtected(true);
        let (mut token, mut man) = (0, None);
        MFCreateDXGIDeviceManager(&mut token, &mut man)?;
        let man = man.ok_or(E_FAIL)?;
        man.ResetDevice(&dev, token)?;
        Ok(man)
    }
}

fn engine(hwnd: HWND, stream: IStream, status: Arc<Status>) -> windows::core::Result<IMFMediaEngineEx> {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED); // winit thường đã khởi tạo rồi
        let mut attr = None;
        MFCreateAttributes(&mut attr, 3)?;
        let attr = attr.ok_or(E_FAIL)?;
        let notify: IMFMediaEngineNotify = Notify(status).into();
        attr.SetUnknown(&MF_MEDIA_ENGINE_CALLBACK, &notify)?;
        attr.SetUINT64(&MF_MEDIA_ENGINE_PLAYBACK_HWND, hwnd.0 as u64)?;
        if let Ok(man) = gpu() { attr.SetUnknown(&MF_MEDIA_ENGINE_DXGI_MANAGER, &man)?; }
        let factory: IMFMediaEngineClassFactory = CoCreateInstance(&CLSID_MFMediaEngineClassFactory, None, CLSCTX_INPROC_SERVER)?;
        let engine: IMFMediaEngineEx = factory.CreateInstance(0, &attr)?.cast()?;
        let bytes = MFCreateMFByteStreamOnStream(&stream)?;
        engine.SetSourceFromByteStream(&bytes, &BSTR::from("video.mp4"))?;
        Ok(engine)
    }
}

pub struct Video {
    engine: Option<IMFMediaEngineEx>,
    hwnd: HWND,
    status: Arc<Status>,
    area: (i32, i32, i32, i32),
    shown: u8, // số nhịp đã hiện
    rate: f64,
    /// Lúc bắt đầu lần tua đang chạy
    seek: Option<Instant>,
    /// Lúc lần tua gần nhất xong (hoặc lúc mở)
    settled: Instant,
    /// Số giây một lần tua thường mất, để nhắm trước một đoạn
    lag: f64,
}

impl Video {
    /// Gọi trên luồng giao diện. `parent` là HWND của app. Bắt đầu ở giây `start`, đứng yên nếu không `playing`.
    pub fn new(parent: isize, src: impl Read + Seek + Send + 'static, len: u64, start: f64, playing: bool) -> Result<Video, String> {
        if unsafe { LoadLibraryW(w!("mfplat.dll")) }.is_err() { return Err("Windows này thiếu bộ phát video. Hãy cài Media Feature Pack trong Settings > Optional features.".into()) }
        let status = Arc::new(Status::default());
        unsafe { MFStartup(MF_VERSION, MFSTARTUP_FULL) }.map_err(|e| format!("Không mở được bộ phát video: {e}"))?;
        // Slint tạo cửa sổ trong suốt được, nên chỗ nào Windows tô đen sẽ nhìn xuyên ra sau app. Tắt hẳn.
        let solid = DWM_BLURBEHIND { dwFlags: DWM_BB_ENABLE, fEnable: false.into(), ..Default::default() };
        let _ = unsafe { DwmEnableBlurBehindWindow(HWND(parent as *mut c_void), &solid) };
        let hwnd = child(HWND(parent as *mut c_void)).map_err(|e| format!("Không tạo được khung video: {e}"))?;
        let mut v = Video { engine: None, hwnd, status: status.clone(), area: (0, 0, 0, 0), shown: 0, rate: 1.0, seek: None, settled: Instant::now(), lag: 0.2 };
        let stream: IStream = Stream { src: Mutex::new((Box::new(src), None)), pos: Mutex::new(0), len, status: status.clone() }.into();
        let e = engine(hwnd, stream, status).map_err(|e| format!("Không mở được video: {e}"))?;
        unsafe {
            // Chưa có metadata thì đây là vị trí bắt đầu mặc định
            if start > 0.0 { let _ = e.SetCurrentTime(start); }
            let _ = if playing { e.Play() } else { e.Pause() };
        }
        v.engine = Some(e);
        Ok(v)
    }

    /// Vùng đặt hình, tính bằng pixel thật trong cửa sổ app. Hình tự giữ tỉ lệ. Không đổi gì thì gần như miễn phí.
    pub fn place(&mut self, x: i32, y: i32, w: i32, h: i32) {
        // Cửa sổ vừa hiện chưa có gì để vẽ: cho nó vẽ ngoài khung vài nhịp rồi mới đưa vào, để không chớp đen
        let y = if self.shown < 5 { -h - 1 } else { y };
        self.shown = self.shown.saturating_add(1);
        if self.area == (x, y, w, h) { return }
        self.area = (x, y, w, h);
        unsafe {
            if w <= 0 || h <= 0 { let _ = ShowWindow(self.hwnd, SW_HIDE); return }
            // Lần đầu nằm dưới hình cũ (nếu có), để khi hình cũ biến mất là thấy ngay hình mới
            let flags = SWP_NOACTIVATE | SWP_SHOWWINDOW | if self.shown > 1 { SWP_NOZORDER } else { Default::default() };
            let _ = SetWindowPos(self.hwnd, Some(HWND_BOTTOM), x, y, w, h, flags);
            // Engine tự chừa viền đen để giữ tỉ lệ
            let black = MFARGB { rgbBlue: 0, rgbGreen: 0, rgbRed: 0, rgbAlpha: 255 };
            if let Some(e) = &self.engine { let _ = e.UpdateVideoStream(None, Some(&RECT { left: 0, top: 0, right: w, bottom: h }), Some(&black)); }
        }
    }

    /// Gọi khoảng 0,5 giây một lần với vị trí của tiếng: lệch ít thì chỉnh tốc độ, lệch nhiều thì tua.
    pub fn sync(&mut self, audio_pos: f64, playing: bool) {
        let Some(e) = self.engine.clone() else { return };
        unsafe {
            if e.GetReadyState() == 0 { return } // chưa đọc xong phần đầu file
            let dur = e.GetDuration();
            let target = if dur.is_finite() && dur > 0.0 { audio_pos.clamp(0.0, dur) } else { audio_pos.max(0.0) };
            let over = dur.is_finite() && target >= dur - 0.3;
            if playing && e.IsPaused().as_bool() && !(over && e.IsEnded().as_bool()) { let _ = e.Play(); }
            if !playing && !e.IsPaused().as_bool() { let _ = e.Pause(); }
            if let Some(t) = self.seek {
                // Chờ lần tua trước xong rồi mới chỉnh tiếp
                match self.status.seeked.lock().unwrap().filter(|&done| done >= t) {
                    Some(done) => { if playing { self.lag = (done - t).as_secs_f64().min(1.5); } self.settled = done; }
                    None if e.IsSeeking().as_bool() || t.elapsed().as_secs_f64() < 2.0 => return,
                    None => self.settled = Instant::now(),
                }
                self.seek = None;
            }
            if e.IsSeeking().as_bool() { return }
            if self.settled.elapsed().as_secs_f64() < 1.0 { return }
            let drift = target - e.GetCurrentTime();
            let mut rate = 1.0;
            if drift.abs() > 0.4 && !(over && e.IsEnded().as_bool()) {
                if e.SetCurrentTime(target + if playing { self.lag } else { 0.0 }).is_ok() { self.seek = Some(Instant::now()); }
            } else if playing && (drift.abs() > 0.06 || (self.rate != 1.0 && drift * (self.rate - 1.0) > 0.0 && drift.abs() > 0.02)) {
                rate = if drift > 0.0 { 1.05 } else { 0.95 };
            }
            if rate != self.rate && e.SetPlaybackRate(rate).is_ok() { self.rate = rate; }
        }
    }

    pub fn pause(&self) { if let Some(e) = &self.engine { unsafe { let _ = e.Pause(); } } }
    /// Đã có khung hình đầu tiên
    pub fn ready(&self) -> bool { self.status.ready.load(SeqCst) }
    /// Lý do, nếu phát hỏng
    pub fn error(&self) -> Option<String> { self.status.error.lock().unwrap().clone() }
    /// Vị trí của hình, để thử độ khớp
    #[allow(dead_code)]
    pub fn time(&self) -> f64 { self.engine.as_ref().map_or(0.0, |e| unsafe { e.GetCurrentTime() }) }
}

impl Drop for Video {
    fn drop(&mut self) {
        self.status.dead.store(true, SeqCst);
        unsafe {
            if let Some(e) = self.engine.take() { let _ = e.Shutdown(); }
            let _ = DestroyWindow(self.hwnd);
            let _ = MFShutdown(); // trả lại RAM và luồng khi thôi xem
        }
    }
}
