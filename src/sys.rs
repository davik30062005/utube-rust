//! Những việc phải nhờ hệ điều hành làm, mỗi hệ một cách.
pub use os::*;

/// Cửa sổ có đang ở trên cùng không, có game toàn màn hình không, có bị khuất không
pub struct Look { pub front: bool, pub game: bool, pub hidden: bool }

#[cfg(windows)]
mod os {
    use super::Look;
    use std::path::PathBuf;
    use windows_sys::Win32::{Foundation::*, System::{ProcessStatus::EmptyWorkingSet, SystemInformation::GetLocalTime, Threading::*}, UI::{Shell::*, WindowsAndMessaging::*}};

    pub const KEYS: &str = "Ctrl+Alt+P phát/dừng, Ctrl+Alt+←/→ chuyển bài, Ctrl+Alt+↑/↓ âm lượng";

    /// Dữ liệu nằm cạnh file exe
    pub fn data_dir() -> PathBuf { std::env::current_exe().unwrap().parent().unwrap().to_path_buf() }

    fn wide(s: &str) -> Vec<u16> { s.encode_utf16().chain([0]).collect() }

    pub fn main_window(_: &slint::Window) -> isize { unsafe { FindWindowW(std::ptr::null(), wide("UTube Rust").as_ptr()) as isize } }

    pub fn already_open() -> bool {
        unsafe {
            CreateMutexW(std::ptr::null(), 0, wide("UTubeRust-single").as_ptr());
            if GetLastError() != ERROR_ALREADY_EXISTS { return false }
            let h = FindWindowW(std::ptr::null(), wide("UTube Rust").as_ptr());
            if !h.is_null() { ShowWindow(h, SW_RESTORE); SetForegroundWindow(h); }
            true
        }
    }

    pub fn trim_memory() { unsafe { EmptyWorkingSet(GetCurrentProcess()); } }

    pub fn look(w: &slint::Window) -> Look {
        unsafe {
            let (mut state, mut pid) = (0, 0);
            SHQueryUserNotificationState(&mut state);
            GetWindowThreadProcessId(GetForegroundWindow(), &mut pid);
            Look { front: pid == GetCurrentProcessId(), game: matches!(state, QUNS_BUSY | QUNS_RUNNING_D3D_FULL_SCREEN), hidden: w.is_minimized() }
        }
    }

    pub fn hour() -> u32 { unsafe { let mut t = std::mem::zeroed(); GetLocalTime(&mut t); t.wHour as u32 } }

    /// Đóng cửa sổ là đường thoát duy nhất, `main` tự lưu sau đó
    pub fn on_quit(_: impl Fn() + 'static) {}
}

#[cfg(target_os = "macos")]
mod os {
    use super::Look;
    use objc2::MainThreadMarker;
    use objc2_app_kit::{NSApplication, NSApplicationWillTerminateNotification, NSView, NSWindowOcclusionState};
    use objc2_foundation::NSNotificationCenter;
    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    use std::{fs::File, path::PathBuf, sync::OnceLock};

    pub const KEYS: &str = "⌃⌥P phát/dừng, ⌃⌥←/→ chuyển bài, ⌃⌥↑/↓ âm lượng";

    /// Không ghi được vào trong gói .app, nên dữ liệu nằm ở ~/Library/Application Support/UTube Rust
    pub fn data_dir() -> PathBuf {
        static DIR: OnceLock<PathBuf> = OnceLock::new();
        DIR.get_or_init(|| {
            let d = std::env::home_dir().expect("không thấy thư mục nhà").join("Library/Application Support/UTube Rust");
            let _ = std::fs::create_dir_all(&d);
            d
        }).clone()
    }

    /// Con trỏ NSView của cửa sổ, 0 nếu chưa có
    pub fn main_window(w: &slint::Window) -> isize {
        match w.window_handle().window_handle().map(|h| h.as_raw()) { Ok(RawWindowHandle::AppKit(h)) => h.ns_view.as_ptr() as isize, _ => 0 }
    }

    /// macOS tự đưa app đang mở lên khi bấm vào biểu tượng; khoá này chặn việc chạy thẳng hai bản cùng ghi một thư viện
    pub fn already_open() -> bool {
        static LOCK: OnceLock<File> = OnceLock::new();
        let Ok(f) = File::create(data_dir().join("app.lock")) else { return false };
        if matches!(f.try_lock(), Err(std::fs::TryLockError::WouldBlock)) { return true }
        let _ = LOCK.set(f); // giữ khoá tới khi thoát
        false
    }

    pub fn trim_memory() {}

    pub fn look(w: &slint::Window) -> Look {
        let front = MainThreadMarker::new().is_some_and(|m| NSApplication::sharedApplication(m).isActive());
        let view = main_window(w) as *const NSView;
        // Bị cửa sổ khác che kín, hoặc nằm ở màn hình ảo khác
        let covered = unsafe { view.as_ref() }.and_then(|v| v.window()).is_some_and(|w| !w.occlusionState().contains(NSWindowOcclusionState::Visible));
        Look { front, game: false, hidden: covered || w.is_minimized() }
    }

    pub fn hour() -> u32 {
        unsafe {
            let (now, mut t) = (libc::time(std::ptr::null_mut()), std::mem::zeroed());
            libc::localtime_r(&now, &mut t);
            t.tm_hour as u32
        }
    }

    /// ⌘Q kết thúc app ngay, không quay về `main`: phải lưu trước lúc đó
    pub fn on_quit(f: impl Fn() + 'static) {
        let b = block2::RcBlock::new(move |_| f());
        // Giữ đăng ký tới hết đời app
        std::mem::forget(unsafe { NSNotificationCenter::defaultCenter().addObserverForName_object_queue_usingBlock(Some(NSApplicationWillTerminateNotification), None, None, &b) });
    }
}
