//! Playlist và số lần nghe, lưu trong library.json trong thư mục dữ liệu của app.
use crate::yt::{app_dir, Track};
use serde::{Deserialize, Serialize};
use std::{collections::HashMap, fs, io::Write};

#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
pub struct Playlist { pub url: String, pub title: String, pub channel: Option<String>, pub tracks: Vec<Track>, pub synced: u64,
    pub hidden: Vec<String> } // id các bài đã gỡ, để đồng bộ không đưa chúng trở lại

#[derive(Serialize, Deserialize)]
#[serde(default)]
pub struct Library {
    pub playlists: Vec<Playlist>,
    pub channels: Vec<String>,
    pub plays: HashMap<String, (Track, u32)>,
    pub volume: f32,
    pub shuffle: bool,
    pub mix: f32, // số giây mix giữa hai bài, 0 là tắt
    pub resume: HashMap<String, f32>, // video dài: giây đang nghe dở
    pub height: u32, // độ phân giải video tối đa
    pub tone: [i32; 3], // trầm, giữa, cao (dB)
    pub level: bool, // cân bằng âm lượng giữa các bài
    pub wavy: bool, // thanh thời gian gợn sóng
    #[serde(skip)]
    pub unread: bool, // có file mà không đọc được: không được ghi đè
}
impl Default for Library {
    fn default() -> Self { Library { playlists: vec![], channels: vec![], plays: HashMap::new(), volume: 70.0, shuffle: false, mix: 6.0, resume: HashMap::new(), height: 1080, tone: [0; 3], level: false, wavy: true, unread: false } }
}

impl Library {
    pub fn load() -> Self {
        let p = app_dir().join("library.json");
        let b = match fs::read(&p) {
            Ok(b) => b,
            Err(e) => return Library { unread: e.kind() != std::io::ErrorKind::NotFound, ..Self::default() },
        };
        serde_json::from_slice(&b).unwrap_or_else(|_| {
            let _ = fs::rename(&p, p.with_extension("json.hong")); // giữ lại file hỏng, không ghi đè
            Self::default()
        })
    }
    pub fn save(&self) -> std::io::Result<()> {
        if self.unread { return Err(std::io::Error::other("lúc mở app không đọc được file cũ, hãy mở lại app")) }
        let p = app_dir().join("library.json");
        let tmp = p.with_extension("json.tmp");
        let mut f = fs::File::create(&tmp)?;
        f.write_all(&serde_json::to_vec(self)?)?;
        f.sync_all()?; // mất điện cũng không ra file rỗng
        drop(f);
        fs::rename(tmp, p)
    }
    pub fn most_played(&self) -> Vec<Track> {
        let mut v: Vec<_> = self.plays.values().collect();
        v.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.title.cmp(&b.0.title)));
        v.into_iter().take(100).map(|x| x.0.clone()).collect()
    }
}
