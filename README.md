# UTube Rust

Ứng dụng nhẹ cho Windows và macOS để nghe nhạc từ YouTube. Giao diện viết bằng Slint, âm thanh phát bằng rodio, và được viết bằng Rust. Không cần tài khoản Google, không cần cài thêm phần mềm nào khác.

## Chức năng

- **Tìm kiếm** nhạc, video theo từ khóa (mỗi lần lấy tối đa 20 kết quả).
- **Dán link** YouTube: video, playlist, mix (`RD...`) hoặc kênh (`@ten`, `/channel/`, `/c/`, `/user/`). Link playlist riêng tư (`WL`, `LL`) không được hỗ trợ.
- **Nghe nhạc** theo luồng âm thanh m4a của YouTube, đọc theo từng khúc nên bài dài không tốn nhiều RAM.
- **Trang chủ**: mục "Nghe lại", "Nghe nhiều" (100 bài nghe nhiều nhất) và gợi ý "Khám phá".
- **Danh sách hiện dần**: vài bài đầu có là nghe được ngay, không phải đợi nạp hết playlist.
- **Thư viện**: lưu playlist và kênh đã thêm, có nút "Đồng bộ tất cả" để nạp lại danh sách, và xóa khi không cần.
- **Hàng đợi** "Tiếp theo", chế độ **trộn bài**, và **mix chuyển bài** (bật/tắt, chọn số giây chồng lên nhau giữa hai bài).
- **Nhớ chỗ nghe dở** cho video từ 15 phút trở lên.
- **Gỡ bài** khỏi playlist, khỏi "Nghe lại", hoặc gỡ ngay bài đang phát bằng nút thùng rác trên thanh phát. Có 10 giây để hoàn tác.
- **Tua** bằng cách bấm hoặc kéo thanh tiến trình, chỉnh **âm lượng**.
- **Xem video**: bấm nút "Xem video" để xem hình ngay trong app, dùng Windows Media Foundation có sẵn trong Windows hoặc AVFoundation có sẵn trong macOS. Không cần cài VLC.
- **Cài đặt**: độ phân giải video tối đa (360p đến 1080p), chỉnh âm trầm, giữa, cao với 5 kiểu có sẵn, cân bằng âm lượng giữa các bài.
- **Thanh thời gian gợn sóng** khi đang phát, tắt được trong Cài đặt. Tự nghỉ khi thu nhỏ hoặc chơi game toàn màn hình.
- **Ảnh bìa** được tải khi cần, thu nhỏ đúng cỡ, và lấy màu chủ đạo làm nền.
- Dữ liệu (playlist, số lần nghe, vị trí nghe dở, âm lượng) lưu trong `library.json`: trên Windows ở cùng thư mục với file exe, trên macOS ở `~/Library/Application Support/UTube Rust`.

## Phím tắt

Hoạt động cả khi cửa sổ app không được chọn:

| Windows | macOS | Tác dụng |
|---|---|---|
| `Ctrl` + `Alt` + `P` | `⌃` + `⌥` + `P` | Phát / tạm dừng |
| `Ctrl` + `Alt` + `→` | `⌃` + `⌥` + `→` | Bài kế tiếp |
| `Ctrl` + `Alt` + `←` | `⌃` + `⌥` + `←` | Bài trước |
| `Ctrl` + `Alt` + `↑` / `↓` | `⌃` + `⌥` + `↑` / `↓` | Tăng / giảm âm lượng 5 |
| Phím Play/Pause, Next, Previous trên bàn phím đa phương tiện | Như bên Windows | Giống các phím tương ứng ở trên |

Trên macOS, `⌃` là Control và `⌥` là Option, không cần cấp quyền gì. Phím đa phương tiện, nút trên tai nghe và Control Center điều khiển app qua mục Đang phát (Now Playing) của macOS.

Khi đang xem video: `Space` phát / dừng, `F` hoặc bấm đúp để xem toàn màn hình, `←` / `→` tua 10 giây, `Esc` thoát.

## Tải về dùng ngay

### Windows

Vào mục **Releases** rồi chọn một trong hai:

- **`UTubeRust-Setup-….exe`**: bộ cài, không cần quyền quản trị. Có biểu tượng trong Start và gỡ được trong Settings. Cài đè bản mới thì thư viện vẫn còn.
- **File zip**: bản không cần cài. Giải nén vào một thư mục ghi được (không phải `Program Files`) rồi mở `utube-rust.exe`.

File exe chưa có chữ ký số nên Windows SmartScreen có thể hiện cảnh báo.

### macOS

Cần macOS 11 trở lên, chạy được trên cả máy Intel và Apple Silicon.

1. Vào mục **Releases**, tải file `.dmg`.
2. Mở file `.dmg` rồi kéo **UTube Rust** vào **Applications**.
3. App chưa được Apple công chứng nên lần mở đầu sẽ bị chặn. Vào **System Settings > Privacy & Security**, bấm **Open Anyway**. Hoặc chạy lệnh:

```
xattr -dr com.apple.quarantine "/Applications/UTube Rust.app"
```

Lần đầu mở, app tự tải yt-dlp và Deno (cả Windows và macOS).

## Tự build

### Windows

Cần Windows 10 trở lên và Rust (toolchain MSVC).

```
cargo build --release
```

File chạy nằm ở `target\release\utube-rust.exe`.

Tạo bộ cài bằng [Inno Setup](https://jrsoftware.org/isinfo.php): `ISCC.exe installer\setup.iss`, kết quả nằm trong `dist`.

Lưu ý: đường dẫn thư mục dự án quá dài sẽ làm linker MSVC báo lỗi. Hãy đặt mã nguồn ở một thư mục ngắn, ví dụ `C:\src\utube-rust`.

### macOS

Cần Rust và Xcode Command Line Tools (`xcode-select --install`).

```
cargo build --release
```

File chạy nằm ở `target/release/utube-rust`.

Tạo gói `.app` và `.dmg` cho cả Intel và Apple Silicon: `installer/mac.sh`, kết quả nằm trong `dist`. Muốn build nhanh cho một loại máy: `ARCHS="aarch64-apple-darwin" installer/mac.sh`.

### yt-dlp và Deno

**yt-dlp và Deno được tải tự động ở lần chạy đầu.** Nếu thiếu `yt-dlp.exe` hoặc `deno.exe` cạnh file exe (trên macOS là yt-dlp và deno trong `~/Library/Application Support/UTube Rust`), app sẽ tải từ trang phát hành chính thức trên GitHub (`yt-dlp/yt-dlp` và `denoland/deno`). Mỗi tệp được kiểm tra SHA-256 theo danh sách checksum của chính nhà phát triển trước khi lưu. Nếu sai mã, tệp tải về sẽ bị xóa và app báo lỗi. Trên Windows, thư mục chứa file exe cần cho phép ghi. Hai file này không nằm trong repo.

## Giới hạn

- Chỉ phát nội dung công khai. Không đăng nhập, nên không xem được video thành viên, video giới hạn độ tuổi hay playlist riêng tư.
- Cần kết nối Internet. Mỗi bài cần vài giây để lấy link phát từ YouTube.
- Khi YouTube thay đổi, app thử tự cập nhật yt-dlp một lần mỗi lần mở. Nếu vẫn lỗi, hãy chờ bản cập nhật của app.
- Chỉ chạy trên Windows 10 trở lên và macOS 11 trở lên.

## Thành phần dùng trong app

Giao diện làm bằng [Slint](https://slint.dev) (Made with Slint). Lấy dữ liệu nhờ [yt-dlp](https://github.com/yt-dlp/yt-dlp) và [Deno](https://deno.com).

[![Made with Slint](https://raw.githubusercontent.com/slint-ui/slint/master/logo/MadeWithSlint-logo-whitebg.png)](https://slint.dev)

## Đóng góp

Xem [CONTRIBUTING.md](CONTRIBUTING.md).

## Giấy phép

Mã nguồn phát hành theo [giấy phép MIT](LICENSE). Các thành phần đi kèm giữ giấy phép riêng: Slint dùng theo giấy phép miễn phí bản quyền của họ (cần giữ huy hiệu "Made with Slint" ở trên), phông biểu tượng `ui/icons.ttf` là MIT của Microsoft.

## Lưu ý pháp lý

Đây là dự án không chính thức, không liên kết với YouTube hay Google. Việc lấy luồng phát ngoài trình phát của YouTube có thể vi phạm Điều khoản dịch vụ của YouTube. Chỉ dùng cho mục đích cá nhân và tự chịu trách nhiệm khi sử dụng.

---

## English summary

UTube Rust is a lightweight Windows and macOS audio player for YouTube, written in Rust with a Slint UI and rodio playback. It searches YouTube and plays video, playlist, mix and channel links as audio, with shuffle, a queue, optional track mixing, resume for long videos, and an in-app video view through Windows Media Foundation or AVFoundation (no VLC). It uses yt-dlp and Deno, which are downloaded from their official GitHub releases on first run and verified by SHA-256. Build with `cargo build --release`; on Windows, keep the project path short to avoid MSVC linker errors. On macOS (11+, Intel and Apple Silicon), `installer/mac.sh` builds a universal `.app` and `.dmg`; the app is not notarized, so allow it on first launch in System Settings > Privacy & Security > Open Anyway. This is an unofficial project, not affiliated with YouTube or Google, and fetching streams outside YouTube's own player may violate YouTube's terms.
