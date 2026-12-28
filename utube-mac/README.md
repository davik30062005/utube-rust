# UTube Mac (Native Swift / AppKit)

Phiên bản viết lại hoàn toàn bằng **Swift thuần macOS** (AppKit, CoreAnimation GPU, AVFoundation, MediaToolbox, MediaPlayer, Carbon, CryptoKit, Network) dựa trên thiết kế và tính năng của dự án gốc **[davik30062005/utube-rust](https://github.com/davik30062005/utube-rust)**.

Được tối ưu đặc biệt cho macOS (cả Intel `x86_64` và Apple Silicon `arm64`) nhằm giảm tối đa lượng RAM tiêu thụ và tăng tốc độ mở link YouTube.

## Điểm nổi bật so với bản đa nền tảng (CPU renderer)

| Chỉ số (đo trên macOS 15 Retina) | UTube Rust (Slint CPU) | **UTube Mac (Swift AppKit GPU)** |
|---|---|---|
| **RAM thực tế (Activity Monitor)** | 80 MB (đỉnh 161 MB) | **34–45 MB (đỉnh 63 MB)** |
| **Kích thước file chạy** | ~24 MB | **~750 KB** |
| **Kích thước bộ cài `.dmg`** | ~10 MB | **~450 KB** |
| **Tốc độ gọi `yt-dlp` trên macOS 15** | 17–42s (PyInstaller 1 file bị Gatekeeper quét lại mỗi lần) | **~0.5–2s** (dùng `yt-dlp_macos.zip` onedir giải nén 1 lần) |
| **Phát & tua video dài nhiều tiếng** | Qua `HttpSource` + `rodio` | **Loopback fMP4 HLS Proxy** (`sidx` → `AVPlayer`) phát & tua tức thì cả video 6+ tiếng |

## Tính năng đầy đủ

- **Tìm kiếm & dán link YouTube**: video, playlist, mix (`RD...`), kênh (`@handle`, `/channel/`, `/c/`, `/user/`). Tự loại trừ playlist riêng tư (`WL`, `LL`).
- **Trang chủ & Thư viện**: Lời chào theo giờ, **Nghe lại** (bài nghe > 30 giây), **Nghe nhiều** (Top 100), **Khám phá**, nạp playlist dần (nghe ngay vài bài đầu không cần chờ tải hết), **Đồng bộ tất cả**, gỡ bài có **Hoàn tác 10 giây**.
- **Phát nhạc mượt & siêu nhẹ RAM**:
  - `AVPlayer` + loopback fMP4 HLS proxy trên `127.0.0.1` (`HLSStreamProxy.swift`), tự chuyển sang luồng dự phòng (`spare`) nếu YouTube từ chối HTTP 403 giữa chừng.
  - **Mix chuyển bài** (tắt / 3s / 6s / 10s, equal-power crossfade).
  - **Trộn bài**, hàng đợi **Tiếp theo**, **Nhớ chỗ nghe dở** cho video ≥ 15 phút.
- **Chỉnh âm thanh theo thời gian thực (`MTAudioProcessingTap`)**: EQ 3 dải (Trầm 120 Hz, Giữa 1.5 kHz, Cao 6 kHz, `-12..+12 dB`), 5 preset (`Gốc`, `Bass mạnh`, `Rõ giọng`, `Sáng`, `Dịu`), **Cân bằng âm lượng** chuẩn BS.1770 LUFS + limiter chống rè.
- **Xem video phần cứng trong app**: `AVPlayerLayer` đồng bộ đồng hồ với âm thanh, chọn độ phân giải tối đa (360p–1080p), hỗ trợ `Space`, `F` / bấm đúp toàn màn hình, `←`/`→` tua 10 giây, `Esc` thoát.
- **Thanh thời gian gợn sóng vẽ bằng GPU (`CAShapeLayer`)**: tự nghỉ khi thu nhỏ hoặc bị cửa sổ khác che khuất; tự gọi `malloc_zone_pressure_relief` giải phóng RAM.
- **Phím tắt toàn hệ thống & Now Playing**: `⌃⌥P`, `⌃⌥←/→`, `⌃⌥↑/↓` qua Carbon (không cần cấp quyền Accessibility) + điều khiển qua phím media / AirPods / Control Center.
- **Tương thích thư viện cũ**: dùng chung `~/Library/Application Support/UTube Rust` (`library.json`, `yt-dlp`, `deno`). Tự động tải và kiểm tra mã SHA-256 (`CryptoKit`) ở lần chạy đầu.

## Cài đặt & tự build

Yêu cầu **macOS 12 trở lên** và **Xcode Command Line Tools** (`xcode-select --install`).

```bash
./build_app.sh
```

Kết quả nằm trong `dist/`:
- `dist/UTube Mac.app`
- `dist/UTubeMac-1.0.0.dmg`

Nếu macOS chặn ở lần mở đầu do app chưa công chứng (ad-hoc signed):
```bash
xattr -dr com.apple.quarantine "/Applications/UTube Mac.app"
```

### Kiểm thử nhanh qua dòng lệnh
```bash
build/utube-mac --test
build/utube-mac --check "lofi"
```

---

## English Summary

**UTube Mac** is a 100% native macOS Swift rewrite (AppKit, CoreAnimation, AVFoundation, MediaToolbox, MediaPlayer, Carbon, CryptoKit, Network) of **[davik30062005/utube-rust](https://github.com/davik30062005/utube-rust)**. By replacing CPU software rendering with GPU-composited AppKit/CoreAnimation, using macOS's `AVPlayer` with a local fMP4 HLS `sidx` proxy + `MTAudioProcessingTap` for real-time 3-band EQ & BS.1770 loudness leveling, and switching to the onedir `yt-dlp_macos.zip` release to avoid macOS 15 Gatekeeper re-scans on every launch, it cuts physical RAM usage to **~34–45 MB**, shrinks the app bundle to **< 1 MB**, and resolves YouTube links in **~2 seconds**.

## License

MIT License — based on [davik30062005/utube-rust](https://github.com/davik30062005/utube-rust).
