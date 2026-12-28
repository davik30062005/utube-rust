//! Phím tắt toàn hệ thống (Control + Option), và phím phát nhạc, tai nghe, Trung tâm điều khiển của macOS.
use block2::RcBlock;
use global_hotkey::{hotkey::{Code, HotKey, Modifiers}, GlobalHotKeyEvent, GlobalHotKeyManager, HotKeyState};
use objc2::{rc::Retained, runtime::AnyObject};
use objc2_foundation::{NSDictionary, NSNumber, NSString};
use objc2_media_player::*;
use std::{ptr::NonNull, sync::Arc};

#[derive(Clone, Copy)]
pub enum Key { Toggle, Play, Pause, Next, Prev, Up, Down }

/// Gọi trên luồng giao diện
pub fn spawn(on: impl Fn(Key) + Send + Sync + 'static) {
    let on = Arc::new(on);
    let ca = Some(Modifiers::CONTROL | Modifiers::ALT);
    let keys = [(Code::KeyP, Key::Toggle), (Code::ArrowRight, Key::Next), (Code::ArrowLeft, Key::Prev), (Code::ArrowUp, Key::Up), (Code::ArrowDown, Key::Down)]
        .map(|(c, k)| (HotKey::new(ca, c), k));
    if let Ok(m) = GlobalHotKeyManager::new() {
        for (h, _) in &keys { let _ = m.register(*h); } // app khác đã chiếm phím nào thì bỏ qua phím đó
        std::mem::forget(m); // bỏ đi là mất phím tắt
    }
    let f = on.clone();
    GlobalHotKeyEvent::set_event_handler(Some(move |e: GlobalHotKeyEvent| if e.state == HotKeyState::Pressed {
        if let Some(k) = keys.iter().find(|k| k.0.id() == e.id) { f(k.1) }
    }));
    unsafe {
        let c = MPRemoteCommandCenter::sharedCommandCenter();
        for (cmd, k) in [(c.togglePlayPauseCommand(), Key::Toggle), (c.playCommand(), Key::Play), (c.pauseCommand(), Key::Pause), (c.nextTrackCommand(), Key::Next), (c.previousTrackCommand(), Key::Prev)] {
            let f = on.clone();
            let b = RcBlock::new(move |_: NonNull<MPRemoteCommandEvent>| { f(k); MPRemoteCommandHandlerStatus::Success });
            std::mem::forget(cmd.addTargetWithHandler(&b));
        }
    }
}

/// Báo cho macOS bài đang phát. Có báo thì phím phát nhạc mới tới được app này.
pub fn now_playing(title: &str, artist: &str, secs: f64, at: f64, playing: bool) {
    unsafe {
        let text = |s: &str| -> Retained<AnyObject> { Retained::cast_unchecked(NSString::from_str(s)) };
        let num = |v: f64| -> Retained<AnyObject> { Retained::cast_unchecked(NSNumber::new_f64(v)) };
        let info = NSDictionary::from_retained_objects(
            &[MPMediaItemPropertyTitle, MPMediaItemPropertyArtist, MPMediaItemPropertyPlaybackDuration, MPNowPlayingInfoPropertyElapsedPlaybackTime, MPNowPlayingInfoPropertyPlaybackRate],
            &[text(title), text(artist), num(secs), num(at), num(playing as u8 as f64)]);
        let c = MPNowPlayingInfoCenter::defaultCenter();
        c.setNowPlayingInfo(Some(&info));
        c.setPlaybackState(if playing { MPNowPlayingPlaybackState::Playing } else { MPNowPlayingPlaybackState::Paused });
    }
}
