# Đóng góp cho UTube Rust

Cảm ơn bạn đã muốn giúp. Báo lỗi, góp ý hay gửi mã đều được.

## Báo lỗi

Mở một [Issue](https://github.com/davik30062005/utube-rust/issues) và ghi:

- Windows hay macOS, phiên bản nào, và phiên bản app.
- Bạn đã làm gì, app làm gì, đáng ra phải thế nào.
- Link YouTube gây lỗi, nếu có. Đừng gửi file `library.json`: trong đó có lịch sử nghe của bạn.

## Gửi mã

1. Bấm **Fork**, rồi tạo một nhánh mới trên bản của bạn.
2. Sửa, chạy `cargo test`, mở app thử lại.
3. Mở Pull Request vào `main`, nói ngắn gọn đã đổi gì và vì sao. Đổi giao diện thì kèm ảnh.

Mỗi Pull Request chỉ nên làm một việc. Việc lớn thì mở Issue hỏi trước để khỏi mất công. GitHub sẽ tự build và chạy thử trên cả Windows và macOS.

Cách build nằm trong [README](README.md#tự-build). App chỉ build được trên Windows và macOS.

## Mã nằm ở đâu

| File | Việc |
|---|---|
| `ui/app.slint` | Giao diện |
| `src/main.rs` | Nối giao diện với phần còn lại, hàng chờ, thư viện |
| `src/yt.rs` | Hỏi YouTube qua yt-dlp |
| `src/stream.rs`, `src/player.rs`, `src/tone.rs` | Tải, phát và chỉnh tiếng |
| `src/store.rs` | Đọc, ghi `library.json` |
| `src/deps.rs` | Tải yt-dlp và Deno lần đầu |
| `src/sys.rs` | Những việc phải nhờ hệ điều hành |
| `src/video.rs`, `src/hotkeys.rs` | Hình và phím tắt trên Windows |
| `src/video_mac.rs`, `src/mp4.rs`, `src/hotkeys_mac.rs` | Hình và phím tắt trên macOS |
| `installer/` | Đóng gói |

## Quy ước

- Chữ trên giao diện và ghi chú trong mã viết bằng tiếng Việt, ngắn gọn.
- Đừng chạy `cargo fmt` cho cả dự án: mã viết theo kiểu dòng dài, định dạng lại sẽ làm rối phần thay đổi.
- Lệnh riêng của Windows hoặc macOS đặt trong các file ở bảng trên, đừng rải vào chỗ khác.
- Hạn chế thêm thư viện mới. App cần nhẹ.
- `library.json` cũ phải luôn đọc được.

## Thử không cần giao diện

- `cargo run -- --check "lofi"`: tìm, lấy link và phát thử không tiếng (cần mạng, và app đã mở ít nhất một lần để có yt-dlp).
- `cargo run -- --check-video file.mp4`: phát thử một file hình H.264 phân mảnh (chỉ macOS).

## Giấy phép

Mã bạn gửi được phát hành theo [giấy phép MIT](LICENSE) như phần còn lại của dự án.
