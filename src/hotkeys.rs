//! Phím tắt toàn hệ thống, dùng được khi đang ở trong game.
use std::ptr::null_mut;
use windows_sys::Win32::UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*};

#[derive(Clone, Copy)]
pub enum Key { Toggle, Next, Prev, Up, Down }

pub fn spawn(on: impl Fn(Key) + Send + 'static) {
    std::thread::spawn(move || unsafe {
        let ca = MOD_CONTROL | MOD_ALT;
        let keys = [
            (ca | MOD_NOREPEAT, b'P' as u32, Key::Toggle), (ca | MOD_NOREPEAT, VK_RIGHT as u32, Key::Next),
            (ca | MOD_NOREPEAT, VK_LEFT as u32, Key::Prev), (ca, VK_UP as u32, Key::Up), (ca, VK_DOWN as u32, Key::Down),
            (MOD_NOREPEAT, VK_MEDIA_PLAY_PAUSE as u32, Key::Toggle), (MOD_NOREPEAT, VK_MEDIA_NEXT_TRACK as u32, Key::Next),
            (MOD_NOREPEAT, VK_MEDIA_PREV_TRACK as u32, Key::Prev),
        ];
        for (i, (m, vk, _)) in keys.iter().enumerate() { RegisterHotKey(null_mut(), i as i32, *m, *vk); }
        let mut m: MSG = std::mem::zeroed();
        while GetMessageW(&mut m, null_mut(), 0, 0) > 0 {
            if m.message == WM_HOTKEY { if let Some(k) = keys.get(m.wParam) { on(k.2) } }
        }
    });
}
