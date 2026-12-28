#![windows_subsystem = "windows"]
mod art; mod deps; mod logo; mod player; mod store; mod stream; mod sys; mod tone; mod yt;
#[cfg_attr(target_os = "macos", path = "hotkeys_mac.rs")] mod hotkeys;
#[cfg_attr(target_os = "macos", path = "video_mac.rs")] mod video;
#[cfg(target_os = "macos")] mod mp4;

use player::{Cmd, Event};
use slint::{ComponentHandle, ModelRc, SharedString, VecModel};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::{cell::RefCell, collections::{BTreeMap, BTreeSet}, sync::mpsc::Sender, time::{Duration, Instant, SystemTime, UNIX_EPOCH}};
use store::{Library, Playlist};
use yt::{Input, Track};

slint::include_modules!();

const LONG: u32 = 15 * 60; // từ 15 phút trở lên thì nhớ chỗ nghe dở

#[derive(Clone, PartialEq)]
enum View { Home, Settings, Top, List(String), Search(String, Vec<Track>) }

/// Hình đang xem. Khi tua, hình cũ đứng yên tại chỗ cho tới khi hình mới có khung đầu tiên.
struct Show { src: stream::HttpSource, now: Option<video::Video>, next: Option<(video::Video, f32)>, old: Option<(video::Video, u8)> }

/// Bài vừa gỡ, đủ để hoàn tác: ở playlist nào và vị trí mấy, đã nghe mấy lần, vị trí trong hàng chờ
struct Removed { track: Track, list: Option<(String, usize)>, plays: Option<u32>, queued: Option<usize> }

struct Player {
    loading: BTreeSet<String>, wrong: BTreeMap<String, String>, // playlist đang nạp; playlist nạp lỗi và lý do
    removed: Option<Removed>, undo_timer: slint::Timer, source: Option<String>, gone: Option<String>, // bài đang phát đã bị gỡ: hết bài thì bỏ khỏi hàng chờ
    ui: App, lib: Library, tx: Sender<Cmd>, view: View,
    queue: Vec<Track>, at: usize, upcoming: usize, history: Vec<usize>,
    gen: u64, reopened: u64, playing: bool, counted: bool, fails: u32, prefetching: bool,
    seeking: Option<f32>, stopped: bool, retried: Option<(String, f32)>, // bài đã nối lại một lần, và ở giây nào
    cued: Option<(String, stream::HttpSource)>, seed: u64, pos: f32, saved: f32,
    watching: bool, video: Option<Show>, timer: slint::Timer, seek_timer: slint::Timer, hint_timer: slint::Timer,
    #[cfg(target_os = "macos")]
    told: Option<(String, bool, f64, Instant)>, // bài, đang phát hay không, giây thứ mấy, báo lúc nào
    heard: Instant, hold: Option<Instant>, // lúc nhận vị trí gần nhất; tiếng đang chờ hình từ lúc nào
}

thread_local! { static P: RefCell<Option<Player>> = const { RefCell::new(None) }; }

fn with(f: impl FnOnce(&mut Player)) { P.with(|p| if let Some(p) = p.borrow_mut().as_mut() { f(p) }) }
/// Chạy trên luồng giao diện, gọi được từ luồng bất kỳ
fn ui(f: impl FnOnce(&mut Player) + Send + 'static) { let _ = slint::invoke_from_event_loop(move || with(f)); }
fn apply(l: &Library) {
    yt::MAX.store(l.height, Ordering::Relaxed);
    tone::set(tone::Tone { gains: l.tone.map(|g| g.clamp(-12, 12) as f32), level: l.level });
}
fn now() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs() }
fn time(s: u32) -> String {
    if s >= 3600 { format!("{}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60) } else { format!("{}:{:02}", s / 60, s % 60) }
}

fn model(t: &[Track]) -> ModelRc<TrackItem> {
    ModelRc::new(VecModel::from(t.iter().map(|t| TrackItem {
        id: t.id.as_str().into(), title: t.title.as_str().into(), artist: t.artist.as_str().into(),
        time: if t.secs > 0 { time(t.secs).into() } else { "".into() },
    }).collect::<Vec<_>>()))
}

impl Player {
    fn status(&self, s: impl Into<SharedString>) { self.ui.set_can_undo(false); self.ui.set_status(s.into()); }
    fn save(&self) { if let Err(e) = self.lib.save() { self.status(format!("Không lưu được library.json: {e}")); } }
    fn list(&mut self, url: &str) -> Option<&mut Playlist> { self.lib.playlists.iter_mut().find(|p| p.url == url) }

    fn shown_list(&self) -> Option<String> { if let View::List(u) = &self.view { Some(u.clone()) } else { None } }
    fn visible(&self) -> Vec<Track> {
        match &self.view {
            View::Home | View::Top => self.lib.most_played(),
            View::List(u) => self.lib.playlists.iter().find(|p| p.url == *u).map(|p| p.tracks.clone()).unwrap_or_default(),
            View::Search(_, t) => t.clone(),
            View::Settings => vec![],
        }
    }

    fn refresh(&self) {
        let items: Vec<ListItem> = self.lib.playlists.iter().map(|p| ListItem {
            title: p.title.as_str().into(),
            sub: if p.synced == 0 && self.loading.contains(&p.url) { "Đang nạp…".into() } else if self.wrong.contains_key(&p.url) && p.tracks.is_empty() { "Không nạp được".into() } else if p.synced == 0 { "Bấm để nạp".into() } else { format!("{} bài", p.tracks.len()).into() },
            cover: p.tracks.first().map_or("", |t| &t.id).into(),
            removable: true,
        }).collect();
        self.ui.set_lists(ModelRc::new(VecModel::from(items)));
        self.ui.set_home_tracks(model(&self.lib.most_played().into_iter().take(8).collect::<Vec<_>>()));
        let (sel, kind, head, empty) = match &self.view {
            View::Home => (-3, "", String::new(), ""),
            View::Settings => (-4, "", String::new(), ""),
            View::Top => (-2, "Dành cho bạn", "Nghe nhiều".to_string(), "Các bài bạn nghe trên 30 giây sẽ hiện ở đây, bài nghe nhiều nhất đứng đầu."),
            View::List(u) => match self.lib.playlists.iter().position(|p| p.url == *u) {
                Some(i) => (i as i32, if u.ends_with("/videos") { "Kênh" } else { "Playlist" }, self.lib.playlists[i].title.clone(), if let Some(e) = self.wrong.get(u) { e.as_str() } else if self.lib.playlists[i].synced == 0 { "Đang nạp danh sách bài…" } else { "Playlist này không có bài nào phát được." }),
                None => (-3, "", String::new(), ""),
            },
            View::Search(h, _) => (-1, "Tìm kiếm", h.clone(), "Không tìm thấy bài nào."),
        };
        let t = self.visible();
        let mins = t.iter().map(|t| t.secs as u64).sum::<u64>() / 60;
        let long = if mins >= 60 { format!("{} giờ {} phút", mins / 60, mins % 60) } else { format!("{mins} phút") };
        if self.ui.get_selected() != sel || self.ui.get_heading() != head.as_str() { self.ui.invoke_enter_page(); }
        self.ui.set_selected(sel);
        self.ui.set_kind(kind.into());
        self.ui.set_heading(head.into());
        self.ui.set_empty_text(empty.into());
        self.ui.set_summary(if t.is_empty() { "".into() } else { format!("{} bài, {long}", t.len()).into() });
        self.ui.set_cover(t.first().map_or("", |t| &t.id).into());
        self.ui.set_tracks(model(&t));
        self.mark();
    }
    fn up_next(&self) {
        let n = self.queue.len();
        let next: Vec<Track> = if n < 2 { vec![] } else if self.lib.shuffle { vec![self.queue[self.upcoming].clone()] }
            else { (1..n.min(31)).map(|k| self.queue[(self.at + k) % n].clone()).collect() };
        self.ui.set_up_next(model(&next));
    }
    fn mark(&self) {
        let cur = self.queue.get(self.at).and_then(|q| self.visible().iter().position(|t| t.id == q.id));
        self.ui.set_current(cur.map_or(-1, |i| i as i32));
    }

    // ---- Phát nhạc ----
    fn random(&mut self) -> u64 { self.seed ^= self.seed << 13; self.seed ^= self.seed >> 7; self.seed ^= self.seed << 17; self.seed }
    fn plan_next(&mut self) {
        let n = self.queue.len().max(1);
        self.upcoming = if self.lib.shuffle && n > 1 {
            (self.at + 1 + (self.random() % (n as u64 - 1)) as usize) % n
        } else { (self.at + 1) % n };
        self.prefetching = false;
        self.up_next();
    }

    fn start(&mut self, queue: Vec<Track>, i: usize) {
        if i >= queue.len() { return } // danh sách trống: giữ nguyên bài đang phát
        self.queue = queue;
        self.source = None;
        self.gone = None;
        if let Some(r) = &mut self.removed { r.queued = None; }
        self.history.clear();
        self.fails = 0;
        self.play(i);
    }
    fn play(&mut self, i: usize) { self.play_from(i, 0.0, None) }
    fn play_from(&mut self, mut i: usize, mix: f32, from: Option<f32>) {
        if i != self.at && self.gone.take().is_some_and(|g| self.queue.get(self.at).is_some_and(|t| t.id == g)) {
            let k = self.at;
            self.unqueue(k);
            if i > k { i -= 1; }
        }
        let Some(t) = self.queue.get(i).cloned() else { return };
        self.at = i;
        self.gen += 1;
        self.counted = false;
        self.playing = true;
        self.stopped = false;
        self.seeking = None;
        self.seek_timer.stop();
        self.heard = Instant::now();
        let from = from.or_else(|| self.lib.resume.get(&t.id).copied()).unwrap_or(0.0);
        (self.pos, self.saved) = (from, from);
        if from > 0.0 { self.status(format!("Nghe tiếp từ {}", time(from as u32))); }
        let cued = self.cued.take().filter(|(id, _)| *id == t.id);
        self.plan_next();
        self.ui.set_now_id(t.id.as_str().into());
        self.ui.set_now_title(t.title.as_str().into());
        self.ui.set_now_artist(t.artist.as_str().into());
        self.ui.set_now_pos(if cued.is_some() { "0:00" } else { "…" }.into());
        self.ui.set_now_len(if t.secs > 0 { time(t.secs).into() } else { "".into() });
        self.ui.set_progress(0.0);
        self.ui.set_playing(true);
        self.mark();

        if self.watching {
            self.drop_video();
            self.ui.set_video_note("Đang tải hình…".into());
            if cued.is_some() { self.load_video(); } // tiếng đã sẵn; nếu chưa thì mở tiếng xong mới tới hình
        }

        let gen = self.gen;
        if mix == 0.0 || cued.is_none() { let _ = self.tx.send(Cmd::Stop); }
        if let Some((_, src)) = cued { let _ = self.tx.send(Cmd::Play(gen, src, from, mix)); return }
        std::thread::spawn(move || {
            let r = listen(&t.id);
            ui(move |p| if p.gen == gen {
                match r {
                    Ok(src) => {
                        let _ = p.tx.send(Cmd::Play(gen, src, from, 0.0));
                        if !p.playing { let _ = p.tx.send(Cmd::Pause(true)); }
                        if p.watching && p.video.is_none() { p.load_video(); }
                    }
                    Err(e) => p.failed(e),
                }
            });
        });
    }
    /// Chuột dừng trên một bài: hỏi link trước, tối đa hai bài cùng lúc
    fn hint(&mut self, id: String) {
        static BUSY: AtomicUsize = AtomicUsize::new(0);
        self.hint_timer.start(slint::TimerMode::SingleShot, Duration::from_millis(120), move || {
            if BUSY.fetch_add(1, Ordering::Relaxed) >= 2 { BUSY.fetch_sub(1, Ordering::Relaxed); return }
            let id = id.clone();
            std::thread::spawn(move || { yt::warm(&id); BUSY.fetch_sub(1, Ordering::Relaxed); });
        });
    }
    /// Nạp sẵn bài kế, để mix được và để bấm "bài sau" là phát ngay
    fn cue_next(&mut self) {
        self.prefetching = true;
        let id = self.queue[self.upcoming].id.clone();
        if self.queue.len() < 2 || self.cued.as_ref().is_some_and(|c| c.0 == id) { return }
        self.cued = None;
        std::thread::spawn(move || if let Ok(src) = listen(&id) {
            ui(move |p| if p.queue.get(p.upcoming).is_some_and(|t| t.id == id) { p.cued = Some((id, src)); })
        });
    }
    fn failed(&mut self, e: String) {
        self.fails += 1;
        if self.fails >= 3 || self.queue.len() < 2 {
            self.playing = false;
            self.stopped = true;
            self.ui.set_playing(false);
            self.ui.set_now_pos("".into());
            self.status(format!("Đã dừng: {e}"));
        } else {
            self.status(format!("Bỏ qua một bài: {e}"));
            let paused = !self.playing;
            self.next();
            if paused { self.toggle(); }
        }
    }
    /// Đang nghe giữa chừng thì đứt (mất mạng, link hết hạn sau khi dừng lâu): lấy link mới, phát tiếp đúng chỗ
    fn broken(&mut self, e: String) {
        let id = self.queue[self.at].id.clone();
        if self.pos <= 0.0 || self.retried.as_ref().is_some_and(|(r, at)| *r == id && self.pos < at + 10.0) { return self.failed(e) }
        yt::forget(&id);
        self.retried = Some((id, self.pos));
        let paused = !self.playing;
        self.play_from(self.at, 0.0, Some(self.pos));
        self.status("Bị đứt kết nối, đang nối lại…");
        if paused { self.toggle(); }
    }
    fn next(&mut self) {
        if self.queue.is_empty() { return }
        self.history.push(self.at);
        if self.history.len() > 200 { self.history.remove(0); }
        self.play(self.upcoming);
    }
    fn prev(&mut self) { if let Some(i) = self.history.pop() { self.play(i) } else if !self.queue.is_empty() { self.play(self.at) } }
    /// Cập nhật giao diện ngay; bấm hay giữ phím tua liên tục thì chỉ tua thật ở lần cuối
    fn seek(&mut self, s: f32) {
        self.pos = s;
        self.seeking = Some(s);
        self.show_pos();
        self.seek_timer.start(slint::TimerMode::SingleShot, Duration::from_millis(150), || with(Player::seek_now));
    }
    fn seek_now(&mut self) {
        let Some(s) = self.seeking else { return };
        if self.video.is_some() && self.playing {
            // Tiếng đợi hình rồi cùng chạy tiếp
            let _ = self.tx.send(Cmd::Pause(true));
            self.hold = Some(Instant::now());
        }
        let _ = self.tx.send(Cmd::Seek(s));
        if let Some(show) = &mut self.video {
            show.src.cancel();
            show.next = None;
            if let Some(v) = &show.now { v.pause(); }
            self.open_part(s);
        }
    }
    fn show_pos(&self) {
        let len = self.queue.get(self.at).map_or(0, |t| t.secs);
        self.ui.set_now_pos(time(self.pos as u32).into());
        self.ui.set_progress(if len > 0 { self.pos / len as f32 } else { 0.0 });
    }
    /// Giây đang nghe lúc này (vị trí chỉ được báo mỗi nửa giây)
    fn clock(&self) -> f32 {
        if self.playing && self.hold.is_none() && self.seeking.is_none() { self.pos + self.heard.elapsed().as_secs_f32().min(1.0) } else { self.pos }
    }
    fn toggle(&mut self) {
        if self.queue.is_empty() {
            let q = self.visible();
            self.start(q, 0);
            self.source = self.shown_list();
            return

        }
        if !self.playing && self.stopped { self.fails = 0; return self.play(self.at) }
        self.playing = !self.playing;
        let _ = self.tx.send(Cmd::Pause(!self.playing || self.hold.is_some()));
        self.heard = Instant::now();
        self.sync_video();
        self.ui.set_playing(self.playing);
    }
    /// Báo bài đang phát cho macOS mỗi khi có gì đổi
    #[cfg(target_os = "macos")]
    fn tell(&mut self) {
        let Some(t) = self.queue.get(self.at) else { return };
        let (at, playing) = (self.clock() as f64, self.playing);
        // Vị trí mà macOS đang tự tính ra từ lần báo trước
        let same = self.told.as_ref().is_some_and(|(id, p, s, when)| *id == t.id && *p == playing && (s + if playing { when.elapsed().as_secs_f64() } else { 0.0 } - at).abs() < 3.0);
        if same { return }
        hotkeys::now_playing(&t.title, &t.artist, t.secs as f64, at, playing);
        self.told = Some((t.id.clone(), playing, at, Instant::now()));
    }
    /// Lưu mọi thứ trước khi thoát
    fn finish(&mut self) {
        self.drop_video();
        if self.queue.get(self.at).is_some_and(|t| t.secs >= LONG && self.pos + 60.0 < t.secs as f32) { let id = self.queue[self.at].id.clone(); self.lib.resume.insert(id, self.pos); }
        self.save()
    }
    // ---- Xem hình ----
    fn watch(&mut self) {
        if self.watching { return self.unwatch() }
        if self.queue.is_empty() { return }
        self.watching = true;
        self.ui.set_watching(true);
        self.timer.start(slint::TimerMode::Repeated, Duration::from_millis(20), || with(Player::video_tick));
        self.load_video();
    }
    fn unwatch(&mut self) {
        self.watching = false;
        self.timer.stop();
        self.drop_video();
        self.ui.set_watching(false);
        self.set_full(false);
        // Trình điều khiển card đồ hoạ còn giữ vài chục MB: trả RAM lại cho Windows
        slint::Timer::single_shot(Duration::from_secs(1), sys::trim_memory);
    }
    fn set_full(&mut self, on: bool) {
        if self.ui.get_full() != on { self.ui.set_full(on); self.ui.window().set_fullscreen(on); }
    }
    fn drop_video(&mut self) {
        self.release();
        if let Some(show) = self.video.take() {
            show.src.shared().close();
            drop(show);
            self.ui.set_repaint(!self.ui.get_repaint()); // khung hình vừa mất, chỗ đó phải được vẽ lại
        }
    }
    /// Cho tiếng chạy tiếp sau khi chờ hình
    fn release(&mut self) {
        if self.hold.take().is_some() { let _ = self.tx.send(Cmd::Pause(!self.playing)); self.heard = Instant::now(); }
    }
    fn sync_video(&mut self) {
        let (at, playing) = (self.clock() as f64, self.playing && self.hold.is_none());
        if let Some(Show { now: Some(v), next: None, .. }) = &mut self.video { v.sync(at, playing); }
    }
    fn load_video(&mut self) {
        self.drop_video();
        self.ui.set_video_note("Đang tải hình…".into());
        let (gen, id) = (self.gen, self.queue[self.at].id.clone());
        std::thread::spawn(move || {
            let open = || yt::picture(&id).and_then(stream::HttpSource::open_video);
            let r = open().or_else(|e| if yt::forget(&id) { open() } else { Err(e) });
            ui(move |p| if p.gen == gen && p.watching && p.video.is_none() {
                match r { Ok(src) => p.open_video(src), Err(e) => p.ui.set_video_note(e.into()) }
            });
        });
    }
    fn open_video(&mut self, src: stream::HttpSource) {
        self.video = Some(Show { src, now: None, next: None, old: None });
        // Mở hình mất khoảng nửa giây: nhắm trước chỗ tiếng sẽ tới
        self.open_part(self.clock() + if self.playing { 1.0 } else { 0.0 });
    }
    /// Chỉ đưa cho bộ phát hình phần file từ giây `s`: nó không đọc mục lục, tua xa là phải dò từ đầu
    fn open_part(&mut self, s: f32) {
        let window = sys::main_window(self.ui.window());
        let Some(show) = &mut self.video else { return };
        let v = show.src.at(s).ok_or("Video này không có mục lục để tua".to_string()).and_then(|(part, _)| {
            let len = part.len();
            video::Video::new(window, part, len, s as f64, false)
        });
        match v { Ok(v) => show.next = Some((v, s)), Err(e) => self.video_failed(e) }
    }
    fn video_failed(&mut self, e: String) { self.drop_video(); self.ui.set_video_note(e.into()); }
    fn video_tick(&mut self) {
        if self.hold.is_some_and(|t| t.elapsed().as_secs() >= 5) { self.release(); } // mạng quá chậm: nghe trước, hình theo sau
        let (clock, held, sought, playing) = (self.clock(), self.hold.is_some(), self.seeking.is_none(), self.playing);
        let k = self.ui.window().scale_factor();
        let px = |x: f32| (x * k).round() as i32;
        let area = (px(self.ui.get_stage_x()), px(self.ui.get_stage_y()), px(self.ui.get_stage_w()), px(self.ui.get_stage_h()));
        let Some(show) = &mut self.video else { return };
        let bad = match (&show.next, &show.now) { (Some((v, _)), _) | (None, Some(v)) => v.error(), _ => None };
        if let Some(e) = show.src.shared().error().or(bad) {
            // Đứt giữa chừng: mở lại hình một lần, hỏng nữa mới báo
            if self.reopened == self.gen { return self.video_failed(e) }
            self.reopened = self.gen;
            yt::forget(&self.queue[self.at].id);
            return self.load_video()
        }

        if let Some((_, n)) = &mut show.old { *n -= 1; if *n == 0 { show.old = None; } }
        let go = show.next.as_ref().is_some_and(|(v, start)| v.ready() && if held { sought } else { !playing || clock >= start - 0.02 });
        if go {
            show.old = show.now.take().map(|v| (v, 10));
            show.now = show.next.take().map(|n| n.0);
        }
        if area.2 > 0 && area.3 > 0 { if let Some(v) = &mut show.now { v.place(area.0, area.1, area.2, area.3); } }
        if go {
            self.ui.set_video_note("".into());
            self.release();
            self.sync_video();
        }
    }
    fn set_volume(&mut self, v: f32) {
        self.lib.volume = v.clamp(0.0, 100.0);
        self.ui.set_volume(self.lib.volume);
        let _ = self.tx.send(Cmd::Volume((self.lib.volume / 100.0).powi(2))); // tai nghe theo thang log
    }
    fn event(&mut self, e: Event) {
        match e {
            Event::Position(g, s) if g == self.gen => {
                // Bấm tua liên tiếp: bỏ qua vị trí của các lần trước, chờ tới lần cuối
                if self.seeking.is_some_and(|to| (s - to).abs() > 3.0) { return }
                self.seeking = None;
                let t = self.queue[self.at].clone();
                self.pos = s;
                self.heard = Instant::now();
                self.sync_video();
                if t.secs >= LONG && (s - self.saved).abs() > 15.0 {
                    self.saved = s;
                    if s + 60.0 < t.secs as f32 { self.lib.resume.insert(t.id.clone(), s); } else { self.lib.resume.remove(&t.id); }
                    self.save();
                }
                self.fails = 0;
                self.show_pos();
                if s > 30.0 && !self.counted {
                    self.counted = true;
                    self.lib.plays.entry(t.id.clone()).or_insert((t.clone(), 0)).1 += 1;
                    self.save();
                    // Thứ tự "nghe nhiều" vừa đổi: vẽ lại để bấm đúng bài
                    if matches!(self.view, View::Home | View::Top) { self.refresh(); }
                }
                if s > 5.0 && !self.prefetching { self.cue_next(); }
                let (mix, next) = (self.lib.mix, &self.queue[self.upcoming]);
                let music = t.secs < LONG && next.secs < LONG && t.secs as f32 > mix * 3.0;
                if self.playing && mix > 0.0 && music && s >= t.secs as f32 - mix && self.cued.as_ref().is_some_and(|c| c.0 == next.id) {
                    self.history.push(self.at);
                    self.play_from(self.upcoming, mix, None);
                }
            }
            Event::Ended(g) if g == self.gen => self.next(),
            Event::Failed(g, e) if g == self.gen => self.broken(e),
            _ => {}
        }
    }

    // ---- Playlist ----
    fn submit(&mut self, text: String) {
        if text.trim().is_empty() { return }
        if self.watching { self.unwatch(); }
        match yt::parse(&text) {
            Err(e) => self.status(e),
            Ok(Input::Search(q)) => {
                self.status("Đang tìm…");
                std::thread::spawn(move || { let r = yt::search(&q); ui(move |p| match r {
                    Ok(t) => { p.view = View::Search(format!("Kết quả: {q}"), t); p.status(""); p.refresh(); }
                    Err(e) => p.status(e),
                }) });
            }
            Ok(Input::Video(id)) => {
                self.status("Đang mở video…");
                std::thread::spawn(move || { let r = yt::video(&id); ui(move |p| match r {
                    Ok(t) => { p.view = View::Search("Video đã dán".into(), vec![t.clone()]); p.status(""); p.start(vec![t], 0); p.refresh(); }
                    Err(e) => p.status(e),
                }) });
            }
            Ok(Input::List(url)) => {
                if self.list(&url).is_none() {
                    self.lib.playlists.push(Playlist { url: url.clone(), title: "Playlist mới".into(), ..Default::default() });
                }
                self.view = View::List(url.clone());
                self.refresh();
                self.sync(vec![url], vec![]);
            }
            Ok(Input::Channel(url)) => {
                if self.lib.channels.contains(&url) { self.view = View::List(format!("{url}/videos")); self.refresh(); }
                self.status("Đang lấy playlist của kênh…");
                self.sync(vec![], vec![url]);
            }
        }
    }

    /// Danh sách "local:" chỉ có trên máy này, không có gì để đồng bộ
    /// Đồng bộ lần lượt ở luồng nền: kênh trước (tìm playlist mới), rồi các playlist.
    fn sync(&mut self, mut lists: Vec<String>, channels: Vec<String>) {
        lists.retain(|u| !u.starts_with("local:") && self.loading.insert(u.clone()));
        if lists.is_empty() && channels.is_empty() { return }
        for u in &lists { self.wrong.remove(u); }
        self.refresh();
        self.status("Đang đồng bộ…");
        std::thread::spawn(move || {
            let mut errors = 0;
            let mut last = String::new();
            for c in channels {
                match yt::channel(&c) {
                    Ok((name, found)) => {
                        lists.push(format!("{c}/videos"));
                        ui(move |p| p.apply_channel(c, name, found));
                    }
                    Err(e) => { errors += 1; last = e }
                }
            }
            for u in lists {
                let url = u.clone();
                let part = |title: &str, tracks: &[Track]| { let (u, title, tracks) = (url.clone(), title.to_string(), tracks.to_vec()); ui(move |p| p.part(u, title, tracks)) };
                match yt::list(&u, part) {
                    Ok((title, tracks)) => ui(move |p| {
                        p.loading.remove(&u);
                        p.wrong.remove(&u);
                        p.grow(&u, &tracks);
                        if let Some(l) = p.list(&u) {
                            if !title.is_empty() && l.channel.is_none() { l.title = title; }
                            l.tracks = tracks.into_iter().filter(|t| !l.hidden.contains(&t.id)).collect();
                            l.synced = now();
                            p.save();
                            p.refresh();
                        }
                    }),
                    Err(e) => {
                        errors += 1;
                        last = e.clone();
                        ui(move |p| { p.loading.remove(&u); p.wrong.insert(u, format!("Không nạp được danh sách này. Bấm lại vào tên nó để thử lần nữa.\n{e}")); p.refresh(); });
                    }
                }
            }
            ui(move |p| p.status(if errors == 0 { "Đã đồng bộ xong.".to_string() } else { format!("{errors} mục lỗi: {last}") }));
        });
    }
    /// Lần nạp đầu của một playlist: hiện những bài đã có, không đợi đủ cả danh sách
    fn part(&mut self, u: String, title: String, tracks: Vec<Track>) {
        let Some(l) = self.list(&u).filter(|l| l.synced == 0) else { return };
        if !title.is_empty() && l.channel.is_none() { l.title = title; }
        let first = l.tracks.is_empty();
        l.tracks = tracks.iter().filter(|t| !l.hidden.contains(&t.id)).cloned().collect();
        self.grow(&u, &tracks);
        self.refresh();
        if first && self.shown_list().as_ref() == Some(&u) { self.hint(tracks[0].id.clone()); } // bấm phát là có tiếng ngay
    }
    /// Đang phát một playlist chưa nạp xong: nối thêm những bài vừa tới vào hàng chờ
    fn grow(&mut self, u: &str, tracks: &[Track]) {
        if self.source.as_deref() != Some(u) || self.queue.is_empty() { return }
        let Some(l) = self.lib.playlists.iter().find(|p| p.url == u && p.synced == 0) else { return };
        let more: Vec<Track> = tracks.iter().filter(|t| !l.hidden.contains(&t.id) && !self.queue.iter().any(|q| q.id == t.id)).cloned().collect();
        if more.is_empty() { return }
        self.queue.extend(more);
        self.plan_next();
    }
    fn apply_channel(&mut self, url: String, name: String, found: Vec<(String, String)>) {
        let videos = format!("{url}/videos");
        if !self.lib.channels.contains(&url) {
            self.lib.channels.push(url.clone());
            self.view = View::List(videos.clone());
        }
        let mut all = vec![(videos, format!("Video mới: {name}"))];
        all.extend(found);
        // Playlist đã bị kênh xoá hoặc ẩn đi thì bỏ
        self.lib.playlists.retain(|p| p.channel.as_ref() != Some(&url) || all.iter().any(|(u, _)| *u == p.url));
        for (u, t) in all {
            match self.list(&u) {
                Some(p) => p.title = t,
                None => self.lib.playlists.push(Playlist { url: u, title: t, channel: Some(url.clone()), ..Default::default() }),
            }
        }
        self.save();
        self.refresh();
    }
    fn pick(&mut self, i: i32) {
        if self.watching { self.unwatch(); }
        self.status("");
        self.view = match i { -4 => View::Settings, -2 => View::Top, i if i >= 0 && (i as usize) < self.lib.playlists.len() => View::List(self.lib.playlists[i as usize].url.clone()), _ => View::Home };
        self.refresh();
        if let View::List(u) = self.view.clone() {
            if self.list(&u).is_some_and(|l| now().saturating_sub(l.synced) > 600) { self.sync(vec![u], vec![]); }
        }
    }
    /// Gỡ một bài khỏi danh sách đang xem
    fn remove_track(&mut self, i: usize, id: &str) {
        let shown = self.visible();
        let Some(track) = shown.get(i).filter(|t| t.id == id).cloned() else { return };
        // Hàng chờ đang phát chính danh sách này thì gỡ luôn ở đó
        let same = self.queue.iter().map(|t| &t.id).filter(|q| self.gone.as_ref() != Some(q)).eq(shown.iter().map(|t| &t.id));
        let k = self.queue.iter().position(|t| t.id == id).filter(|_| same);
        let mut plays = None;
        let list = match self.view.clone() {
            View::Top | View::Home => { plays = self.lib.plays.remove(id).map(|p| p.1); None }
            View::List(u) => self.take_out(&u, id),
            View::Search(..) | View::Settings => return,
        };
        let mut queued = None;
        if k == Some(self.at) { self.gone = Some(id.into()); }
        else if let Some(k) = k { self.unqueue(k); self.plan_next(); queued = Some(k); }
        self.offer_undo(Removed { track, list, plays, queued });
    }
    /// Gỡ bài đang phát (nút trên thanh phát): khỏi playlist đang phát, khỏi "Nghe lại", rồi sang bài kế
    fn remove_current(&mut self) {
        let Some(track) = self.queue.get(self.at).cloned() else { return };
        let plays = self.lib.plays.remove(&track.id).map(|p| p.1);
        let list = self.source.clone().and_then(|u| self.take_out(&u, &track.id));
        let mut queued = None;
        if self.queue.len() > 1 {
            queued = Some(self.at);
            self.gone = Some(track.id.clone());
            let paused = !self.playing;
            self.next();
            if paused { self.toggle(); }
        } else { self.clear(); }
        self.offer_undo(Removed { track, list, plays, queued });
    }
    /// Bỏ bài khỏi playlist và nhớ để đồng bộ không đưa lại. Trả về chỗ cũ của bài.
    fn take_out(&mut self, url: &str, id: &str) -> Option<(String, usize)> {
        let l = self.list(url)?;
        let i = l.tracks.iter().position(|t| t.id == id)?;
        l.tracks.remove(i);
        if !l.hidden.iter().any(|h| h == id) { l.hidden.push(id.into()); }
        Some((url.into(), i))
    }
    /// Dừng hẳn, không còn bài nào trong hàng chờ
    fn clear(&mut self) {
        if self.watching { self.unwatch(); }
        let _ = self.tx.send(Cmd::Stop);
        self.gen += 1; // kết quả tải và sự kiện của bài cũ không còn hiệu lực
        self.seek_timer.stop();
        (self.playing, self.stopped, self.seeking, self.cued, self.gone) = (false, false, None, None, None);
        (self.at, self.upcoming, self.pos) = (0, 0, 0.0);
        self.queue.clear();
        self.history.clear();
        self.ui.set_playing(false);
        self.ui.set_now_id("".into());
        self.ui.set_now_title("Chưa phát bài nào".into());
        self.ui.set_now_artist("".into());
        self.ui.set_now_pos("".into());
        self.ui.set_now_len("".into());
        self.ui.set_progress(0.0);
        self.up_next();
    }
    fn offer_undo(&mut self, r: Removed) {
        self.save();
        self.refresh();
        self.status(format!("Đã gỡ \"{}\"", r.track.title));
        self.ui.set_can_undo(true);
        self.removed = Some(r);
        self.undo_timer.start(slint::TimerMode::SingleShot, Duration::from_secs(10), || with(|p| if p.ui.get_can_undo() { p.status("") }));
    }
    fn undo(&mut self) {
        let Some(r) = self.removed.take() else { return };
        self.undo_timer.stop();
        if let Some(n) = r.plays { self.lib.plays.entry(r.track.id.clone()).or_insert((r.track.clone(), 0)).1 += n; }
        if let Some((u, i)) = &r.list { if let Some(l) = self.list(u) {
            l.hidden.retain(|h| *h != r.track.id);
            if !l.tracks.iter().any(|t| t.id == r.track.id) { l.tracks.insert((*i).min(l.tracks.len()), r.track.clone()); }
        } }
        if self.gone.as_ref() == Some(&r.track.id) { self.gone = None; }
        if let Some(k) = r.queued.filter(|&k| k <= self.queue.len()) {
            self.queue.insert(k, r.track);
            if self.at >= k { self.at += 1; }
            self.history.iter_mut().filter(|h| **h >= k).for_each(|h| *h += 1);
            self.plan_next();
        }
        self.save();
        self.refresh();
        self.status("Đã trả lại bài.");
    }
    /// Bỏ bài thứ `k` khỏi hàng chờ, giữ đúng bài đang phát và các bài đã nghe
    fn unqueue(&mut self, k: usize) {
        self.queue.remove(k);
        if self.at > k { self.at -= 1; }
        self.history.retain(|&h| h != k);
        self.history.iter_mut().filter(|h| **h > k).for_each(|h| *h -= 1);
    }
    fn remove(&mut self, i: usize) {
        if i >= self.lib.playlists.len() { return }
        let p = self.lib.playlists.remove(i);
        // Bỏ mục "Video mới" nghĩa là thôi theo dõi kênh đó
        if let Some(c) = p.channel.filter(|_| p.url.ends_with("/videos")) { self.lib.channels.retain(|x| *x != c); }
        self.view = View::Home;
        self.save();
        self.refresh();
    }
}

/// Mở luồng tiếng. Link nhớ sẵn mà bị từ chối thì hỏi lại link mới một lần.
fn listen(id: &str) -> Result<stream::HttpSource, String> {
    let open = || yt::resolve(id).and_then(stream::HttpSource::open);
    open().or_else(|e| if yt::forget(id) { open() } else { Err(e) })
}

/// Lần đầu mở app: tải yt-dlp và Deno từ trang GitHub chính thức
fn setup() {
    if !deps::missing() { return }
    with(|p| { p.ui.set_setup_failed(false); p.ui.set_setup("Đang chuẩn bị…".into()); });
    std::thread::spawn(|| {
        let r = deps::install(|s| ui(move |p| p.ui.set_setup(s.into())));
        ui(move |p| match r {
            Ok(()) => p.ui.set_setup("".into()),
            Err(e) => { p.ui.set_setup(e.into()); p.ui.set_setup_failed(true); }
        });
    });
}

/// `utube-rust --check-video <file.mp4>`: phát một file hình có sẵn trong cửa sổ app rồi tự thoát, để thử không cần mạng.
#[cfg(target_os = "macos")]
fn check_video(file: String) {
    with(|p| { p.ui.set_setup("".into()); p.ui.set_watching(true); });
    let (timer, t0, mut v) = (Box::leak(Box::new(slint::Timer::default())), Instant::now(), None);
    timer.start(slint::TimerMode::Repeated, Duration::from_millis(20), move || with(|p| {
        let (t, w) = (t0.elapsed().as_secs_f64(), p.ui.window());
        if t < 2.0 { return }
        let v = v.get_or_insert_with(|| video::Video::new(sys::main_window(w), std::fs::File::open(&file).unwrap(), 0, 3.0, false).unwrap());
        let ready = v.ready();
        let [x, y, w, h] = [p.ui.get_stage_x(), p.ui.get_stage_y(), p.ui.get_stage_w(), p.ui.get_stage_h()].map(|x| (x * w.scale_factor()).round() as i32);
        v.place(x, y, w, h);
        if t > 4.0 && t < 8.0 { v.sync(t - 1.0, true); }
        if t >= 8.0 {
            println!("sẵn sàng: {ready}, lỗi: {:?}, giây {:.2}", v.error(), v.time());
            std::process::exit(!(ready && v.error().is_none() && (6.5..7.5).contains(&v.time())) as i32);
        }
    }));
}

/// macOS không có phông chữ và phông biểu tượng của Windows
#[cfg(target_os = "macos")]
fn look_native(app: &App) {
    app.set_ui_font("".into());
    app.global::<Fonts>().set_icons("UTube Icons".into());
}

fn picture(size: u32) -> slint::Image {
    slint::Image::from_rgba8(slint::SharedPixelBuffer::clone_from_slice(&logo::render(size), size, size))
}

/// `utube-rust --check "<từ khoá hoặc link>"`: thử không cần giao diện, in kết quả ra stdout.
fn check(arg: &str) -> Result<(), String> {
    apply(&Library::load());
    let t0 = Instant::now();
    let tracks = match yt::parse(arg)? {
        Input::Search(q) => yt::search(&q)?,
        Input::Video(id) => vec![yt::video(&id)?],
        Input::List(u) => { let (n, t) = yt::list(&u, |n, t| println!("{} bài sau {:.1}s: {n}", t.len(), t0.elapsed().as_secs_f32()))?; println!("đủ {} bài sau {:.1}s", t.len(), t0.elapsed().as_secs_f32()); println!("playlist: {n}"); t }
        Input::Channel(u) => {
            let (n, l) = yt::channel(&u)?;
            println!("channel: {n}, {} playlists, first: {:?}", l.len(), l.first());
            yt::list(&format!("{u}/videos"), |_, _| ())?.1
        }
    };
    println!("{} tracks, first: {:?}", tracks.len(), tracks.first());
    let t = tracks.into_iter().next().ok_or("không có bài")?;
    let t0 = Instant::now();
    let a = yt::resolve(&t.id)?;
    println!("resolve {:.1}s", t0.elapsed().as_secs_f32());
    if let Ok(p) = yt::picture(&t.id) { println!("picture {}p", p.size); }
    let src = stream::HttpSource::open(a)?;
    println!("open {:.1}s, {} bytes", t0.elapsed().as_secs_f32(), src.len());
    let (etx, erx) = std::sync::mpsc::channel();
    let tx = player::spawn(move |e| { let _ = etx.send(e); });
    let _ = tx.send(Cmd::Volume(0.0));
    let _ = tx.send(Cmd::Play(1, src, 0.0, 0.0));
    let mut sought = false;
    while t0.elapsed().as_secs() < 40 {
        match erx.recv().map_err(|e| e.to_string())? {
            Event::Position(_, s) if s > 4.0 && !sought => { sought = true; println!("played {s:.1}s, seeking to {}s", t.secs / 2); let _ = tx.send(Cmd::Seek((t.secs / 2) as f32)); }
            Event::Position(_, s) if s > (t.secs / 2) as f32 + 3.0 => { println!("PLAYED {s:.1}s, total {:.1}s", t0.elapsed().as_secs_f32()); return Ok(()) }
            Event::Position(..) => {}
            Event::Ended(_) => return Err("kết thúc quá sớm".into()),
            Event::Failed(_, e) => return Err(e),
        }
    }
    Err("không phát được trong 40 giây".into())
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.get(1).is_some_and(|a| a == "--check") {
        let r = check(args.get(2).map_or("lofi", |s| s));
        if let Err(e) = &r { println!("FAILED: {e}"); }
        std::process::exit(r.is_err() as i32);
    }
    if sys::already_open() { return }

    let app = App::new().expect("không tạo được cửa sổ");
    let tx = player::spawn(|e| ui(move |p| p.event(e)));
    let mut lib = Library::load();
    // Bản cũ lưu mix theo link không mở được
    for l in lib.playlists.iter_mut().filter(|l| l.synced == 0) { if let Ok(Input::List(u)) = yt::parse(&l.url) { l.url = u; } }
    app.set_logo(picture((30.0 * app.window().scale_factor()).round() as u32));
    app.set_logo_big(picture(64));
    #[cfg(target_os = "macos")]
    look_native(&app);
    app.set_shuffle(lib.shuffle);
    app.set_now_title("Chưa phát bài nào".into());
    app.set_now_artist(sys::KEYS.into());

    app.on_submit(|t| with(|p| p.submit(t.into())));
    app.on_pick(|i| with(|p| p.pick(i)));
    app.on_remove_list(|i| with(|p| p.remove(i as usize)));
    app.on_remove_track(|i, id| with(|p| p.remove_track(i as usize, &id)));
    app.on_remove_current(|| with(Player::remove_current));
    app.on_undo(|| with(Player::undo));
    // Thu nhỏ hoặc đang có game toàn màn hình thì ngừng vẽ thanh sóng.
    // Lúc game chiếm màn hình, Windows có thể bỏ mất vài lần vẽ mà không báo, để lại vệt cũ vì app chỉ vẽ lại phần
    // thay đổi. Vì vậy vẽ mới cả cửa sổ khi người dùng quay lại, và thỉnh thoảng trong lúc đang phát.
    let (weak, look) = (app.as_weak(), slint::Timer::default());
    let (mut was, mut wait) = ((false, false), 0);
    look.start(slint::TimerMode::Repeated, Duration::from_secs(1), move || if let Some(a) = weak.upgrade() {
        let sys::Look { front, game, hidden } = sys::look(a.window());
        a.set_lively(!game && !hidden);
        #[cfg(target_os = "macos")]
        with(Player::tell);
        if !cfg!(windows) { return } // macOS giữ nguyên những gì đã vẽ
        wait += 1;
        let back = (front && !was.0) || (!game && was.1);
        was = (front, game);
        if back { wait = 100; }
        if hidden || !(back || a.get_playing() && wait >= if game { 15 } else { 5 }) { return }
        // Vừa quay lại thì một giây sau vẽ thêm lần nữa, phòng khi màn hình còn đang chuyển
        wait = if back { 4 } else { 0 };
        a.set_fresh(!a.get_fresh());
    });
    app.on_play_track(|i| with(|p| { let q = p.visible(); p.start(q, i as usize); p.source = p.shown_list() }));
    app.on_play_home(|i| with(|p| { let q = p.lib.most_played(); p.start(q, i as usize) }));
    app.on_play_all(|| with(|p| {
        let q = p.visible();
        let i = if p.lib.shuffle && !q.is_empty() { (p.random() % q.len() as u64) as usize } else { 0 };
        p.start(q, i);
        p.source = p.shown_list()
    }));
    app.on_play_queue(|i| with(|p| {
        p.history.push(p.at);
        let i = if p.lib.shuffle { p.upcoming } else { (p.at + 1 + i as usize) % p.queue.len().max(1) };
        p.play(i)
    }));
    app.on_seek(|f| with(|p| if let Some(t) = p.queue.get(p.at) {
        let s = f.clamp(0.0, 1.0) * t.secs as f32;
        p.seek(s);
    }));
    app.on_scrub(|f| with(|p| if let Some(t) = p.queue.get(p.at) { p.ui.set_scrub_text(time((f.clamp(0.0, 1.0) * t.secs as f32) as u32).into()) }));
    app.on_hint(|id| with(|p| p.hint(id.into())));
    app.on_toggle(|| with(Player::toggle));
    app.on_next(|| with(Player::next));
    app.on_prev(|| with(Player::prev));
    app.on_volume_changed(|v| with(|p| p.set_volume(v)));
    app.on_toggle_shuffle(|| with(|p| { p.lib.shuffle = !p.lib.shuffle; p.ui.set_shuffle(p.lib.shuffle); p.plan_next(); p.save(); }));
    app.set_mix(lib.mix as i32);
    app.set_quality(lib.height as i32);
    app.set_bass(lib.tone[0]);
    app.set_mid(lib.tone[1]);
    app.set_treble(lib.tone[2]);
    app.set_level(lib.level);
    app.set_wavy(lib.wavy);
    apply(&lib);
    // Đang kéo thì chỉ nghe thử, thả ra mới lưu
    app.on_tuned(|save| with(|p| {
        let u = &p.ui;
        p.lib.height = u.get_quality().clamp(144, 1080) as u32;
        p.lib.tone = [u.get_bass(), u.get_mid(), u.get_treble()];
        (p.lib.level, p.lib.wavy) = (u.get_level(), u.get_wavy());
        apply(&p.lib);
        if save { p.save(); }
    }));
    app.on_cycle_mix(|| with(|p| {
        p.lib.mix = match p.lib.mix as i32 { 0 => 3.0, 1..=3 => 6.0, 4..=6 => 10.0, _ => 0.0 };
        p.ui.set_mix(p.lib.mix as i32);
        p.status(if p.lib.mix > 0.0 { format!("Mix {} giây khi chuyển bài", p.lib.mix) } else { "Đã tắt mix".into() });
        p.save();
    }));
    app.on_watch(|| with(Player::watch));
    app.on_toggle_full(|| with(|p| { let on = !p.ui.get_full(); p.set_full(on) }));
    app.on_nudge(|d| with(|p| if let Some(t) = p.queue.get(p.at) { let s = (p.pos + d).clamp(0.0, t.secs as f32); p.seek(s) }));
    app.on_retry_setup(setup);
    app.on_sync_all(|| with(|p| {
        let loaded = p.lib.playlists.iter().filter(|l| l.synced > 0 && !(l.channel.is_some() && l.url.ends_with("/videos"))).map(|l| l.url.clone()).collect();
        p.sync(loaded, p.lib.channels.clone());
    }));
    hotkeys::spawn(|k| ui(move |p| match k {
        hotkeys::Key::Toggle => p.toggle(),
        #[cfg(target_os = "macos")]
        hotkeys::Key::Play | hotkeys::Key::Pause => if p.playing != matches!(k, hotkeys::Key::Play) { p.toggle() },
        hotkeys::Key::Next => p.next(),
        hotkeys::Key::Prev => p.prev(),
        hotkeys::Key::Up => { let v = p.lib.volume; p.set_volume(v + 5.0) }
        hotkeys::Key::Down => { let v = p.lib.volume; p.set_volume(v - 5.0) }
    }));

    app.set_greeting(match sys::hour() { 5..=10 => "Chào buổi sáng", 11..=12 => "Chào buổi trưa", 13..=17 => "Chào buổi chiều", _ => "Chào buổi tối" }.into());
    art::install(&app);
    let view = View::Home;
    let mut p = Player {
        loading: Default::default(), wrong: Default::default(),
        ui: app.clone_strong(), lib, tx, view, queue: vec![], at: 0, upcoming: 0, history: vec![],
        removed: None, undo_timer: slint::Timer::default(), source: None, gone: None,
        gen: 0, reopened: 0, playing: false, counted: false, fails: 0, prefetching: false, seeking: None, stopped: false, retried: None, cued: None, seed: now() | 1, pos: 0.0, saved: 0.0,
        #[cfg(target_os = "macos")]
        told: None,
        watching: false, video: None, timer: slint::Timer::default(), seek_timer: slint::Timer::default(), hint_timer: slint::Timer::default(), heard: Instant::now(), hold: None,
    };
    let v = p.lib.volume;
    p.set_volume(v);
    p.refresh();
    P.with(|c| *c.borrow_mut() = Some(p));
    setup();
    // Tỉ lệ màn hình chỉ biết chắc sau khi cửa sổ đã hiện
    slint::Timer::single_shot(Duration::from_millis(50), || with(|p| p.ui.set_logo(picture((30.0 * p.ui.window().scale_factor()).round() as u32))));
    #[cfg(target_os = "macos")]
    if let [_, a, file] = &args[..] { if a == "--check-video" { check_video(file.clone()) } }
    sys::on_quit(|| with(Player::finish));
    app.run().expect("giao diện lỗi");
    with(Player::finish);
}

/// Vẽ giao diện trong bộ nhớ, không mở cửa sổ nào
#[cfg(test)]
mod tests {
    use super::*;
    use slint::platform::{software_renderer::{MinimalSoftwareWindow, RepaintBufferType}, Platform, PointerEventButton, WindowAdapter, WindowEvent};
    use std::{cell::{Cell, RefCell}, rc::Rc};
    const W: u32 = 1800;
    const H: u32 = 1110;
    thread_local! { static CLOCK: Cell<u64> = const { Cell::new(0) }; }
    struct Fake(Rc<MinimalSoftwareWindow>);
    impl Platform for Fake {
        fn create_window_adapter(&self) -> Result<Rc<dyn WindowAdapter>, slint::PlatformError> { Ok(self.0.clone()) }
        fn duration_since_start(&self) -> Duration { Duration::from_millis(CLOCK.get()) }
    }

    #[test]
    fn settings_and_wave() {
        let win = MinimalSoftwareWindow::new(RepaintBufferType::ReusedBuffer);
        slint::platform::set_platform(Box::new(Fake(win.clone()))).unwrap();
        let app = App::new().unwrap();
        art::install(&app);
        win.dispatch_event(WindowEvent::ScaleFactorChanged { scale_factor: 1.5 });
        win.set_size(slint::PhysicalSize::new(W, H));
        app.show().unwrap();
        let buf = RefCell::new(vec![slint::Rgb8Pixel::default(); (W * H) as usize]);
        let step = |ms: u64| {
            CLOCK.set(CLOCK.get() + ms);
            slint::platform::update_timers_and_animations();
            win.draw_if_needed(|r| { r.render(&mut buf.borrow_mut(), W as usize); });
        };
        let area = |f: &dyn Fn()| { // số điểm ảnh được vẽ lại sau khi làm f
            step(33);
            f();
            slint::platform::update_timers_and_animations();
            let mut n = 0;
            win.draw_if_needed(|r| { let s = r.render(&mut buf.borrow_mut(), W as usize).bounding_box_size(); n = s.width * s.height; });
            n
        };
        let run = |ms: u64| for _ in 0..ms.div_ceil(33) { step(33); };
        let shot = |name: &str| if let Ok(d) = std::env::var("SHOTS") {
            let b: Vec<u8> = buf.borrow().iter().flat_map(|p| [p.r, p.g, p.b]).collect();
            image::codecs::jpeg::JpegEncoder::new_with_quality(std::fs::File::create(format!("{d}/{name}.jpg")).unwrap(), 92).encode(&b, W, H, image::ExtendedColorType::Rgb8).unwrap();
        };
        let mouse = |kind: u8, x: f32, y: f32| {
            let position = slint::LogicalPosition::new(x, y);
            win.dispatch_event(match kind { 0 => WindowEvent::PointerMoved { position }, 1 => WindowEvent::PointerPressed { position, button: PointerEventButton::Left }, _ => WindowEvent::PointerReleased { position, button: PointerEventButton::Left } });
            run(33);
        };
        let click = |x, y| { mouse(0, x, y); mouse(1, x, y); mouse(2, x, y); };
        let log = Rc::new(RefCell::new(vec![]));
        let (l, weak) = (log.clone(), app.as_weak());
        app.on_tuned(move |save| { let a = weak.unwrap(); l.borrow_mut().push((save, a.get_quality(), a.get_bass(), a.get_mid(), a.get_treble(), a.get_level(), a.get_wavy())); });
        let weak = app.as_weak();
        app.on_pick(move |i| weak.unwrap().set_selected(i));
        app.set_greeting("Chào buổi tối".into());
        app.set_now_id("x".into());
        app.set_now_title("Bài thử".into());
        app.set_now_artist("Ca sĩ".into());
        app.set_now_pos("1:20".into());
        app.set_now_len("3:36".into());
        app.set_volume(40.0);
        app.set_progress(0.5);
        app.set_playing(true);
        app.set_selected(-3);
        app.invoke_enter_page();
        run(1000);

        // Sóng: đang phát thì trôi, dừng thì đứng yên và thẳng
        let bar = || buf.borrow()[(W * 1056) as usize..].to_vec();
        let a = bar();
        run(200);
        assert!(a != bar(), "sóng phải trôi");
        shot("wave1");
        let t = Instant::now();
        run(3300);
        println!("100 khung hình sóng: {:?}", t.elapsed());
        app.set_playing(false);
        run(800);
        let a = bar();
        run(300);
        assert!(a == bar(), "dừng rồi thì không vẽ lại");
        shot("wave2");
        app.set_playing(true);
        app.set_lively(false);
        run(800);
        let a = bar();
        run(300);
        assert!(a == bar(), "không ai nhìn thì không vẽ");
        app.set_lively(true);

        // Làm mới phải vẽ lại toàn bộ cửa sổ, đổi giờ thì chỉ một góc
        app.set_playing(false);
        run(800);
        let (t, all) = (Instant::now(), area(&|| app.set_fresh(true)));
        println!("vẽ mới cả cửa sổ: {:?}", t.elapsed());
        assert_eq!(all, W * H);
        assert_eq!(area(&|| ()), 0);
        assert!(area(&|| app.set_progress(0.51)) < W * H / 20);
        app.set_playing(true);
        // Kéo, tua, đổi bài lung tung: phần vẽ lại phải giống hệt khi vẽ mới toàn bộ, không sót vệt cũ
        let mut seed = 7u64;
        let mut rnd = move |n: u64| { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; seed % n };
        let mut bad = vec![];
        app.global::<Media>().on_tint(|id, _| { let h = id.bytes().fold(7u32, |a, b| a.wrapping_mul(31).wrapping_add(b as u32 * 977)); slint::Color::from_rgb_u8(h as u8 / 2, (h >> 8) as u8 / 2, (h >> 16) as u8 / 2) });
        for round in 0..25 {
            let mut done = vec![];
            for _ in 0..1 + rnd(5) {
                let (what, x) = (rnd(12), 430.0 + rnd(430) as f32);
                let position = slint::LogicalPosition::new(x, 715.0);
                done.push((what, x as i32));
                match what {
                    0 => win.dispatch_event(WindowEvent::PointerMoved { position }),
                    1 => { win.dispatch_event(WindowEvent::PointerMoved { position }); win.dispatch_event(WindowEvent::PointerPressed { position, button: PointerEventButton::Left }) }
                    2 => win.dispatch_event(WindowEvent::PointerReleased { position, button: PointerEventButton::Left }),
                    3 => win.dispatch_event(WindowEvent::PointerMoved { position: slint::LogicalPosition::new(600.0, 300.0) }),
                    4 => app.set_playing(rnd(2) == 0),
                    5 => app.set_now_title(format!("Bài {}", rnd(99)).into()),
                    // Sang bài khác: tên, màu nền, giờ, thanh thời gian cùng đổi
                    6 | 7 | 8 => { let n = rnd(99); app.set_now_id(format!("b{n}").into()); app.set_now_title(format!("Bài {n}").into()); app.set_now_artist(format!("Ca sĩ {n}").into()); app.set_now_pos(format!("0:{n:02}").into()); app.set_progress(0.0); }
                    _ => app.set_progress(rnd(1000) as f32 / 1000.0),
                }
                for _ in 0..rnd(6) { step(1 + rnd(40)); }
            }
            step(5);
            let part = buf.borrow().clone();
            if round == 0 { shot("part"); }
            win.set_size(slint::PhysicalSize::new(W, H - 3)); step(0);
            win.set_size(slint::PhysicalSize::new(W, H)); step(0);
            let n = part.iter().zip(buf.borrow().iter()).filter(|(a, b)| a != b).count();
            if n > 0 { bad.push((round, n, done)); }
        }
        for b in bad.iter().take(8) { println!("sót {b:?}"); }
        assert!(bad.is_empty(), "{} lượt còn vệt cũ", bad.len());
        win.dispatch_event(WindowEvent::PointerReleased { position: slint::LogicalPosition::new(600.0, 300.0), button: PointerEventButton::Left });
        app.set_playing(true);
        app.set_now_id("x".into());
        app.set_progress(0.5);

        app.invoke_pick(-4);
        run(800);
        shot("set1");
        click(418.0, 237.0); // 480p
        assert_eq!(log.borrow().last(), Some(&(true, 480, 0, 0, 0, false, true)));
        click(428.0, 397.0); // Bass mạnh
        assert_eq!(log.borrow().last(), Some(&(true, 480, 7, 0, 1, false, true)));
        // Kéo "Cao" sang trái hết cỡ: đang kéo thì chưa lưu, thả ra mới lưu
        mouse(0, 590.0, 528.0);
        mouse(1, 590.0, 528.0);
        mouse(0, 300.0, 528.0);
        assert_eq!(log.borrow().last(), Some(&(false, 480, 7, 0, -12, false, true)));
        mouse(2, 300.0, 528.0);
        assert_eq!(log.borrow().last(), Some(&(true, 480, 7, 0, -12, false, true)));
        click(836.0, 581.0); // cân bằng âm lượng
        assert_eq!(log.borrow().last(), Some(&(true, 480, 7, 0, -12, true, true)));
        run(400);
        shot("set2");
        win.dispatch_event(WindowEvent::PointerScrolled { position: slint::LogicalPosition::new(590.0, 300.0), delta_x: 0.0, delta_y: -600.0 });
        run(600);
        shot("set3");
        // Tắt sóng thì thanh thẳng và đứng yên dù đang phát
        app.set_wavy(false);
        run(800);
        let a = bar();
        run(300);
        assert!(a == bar());
        app.set_wavy(true);
        run(800);
        let a = bar();
        run(200);
        assert!(a != bar());
    }
}
