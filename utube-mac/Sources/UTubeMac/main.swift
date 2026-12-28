import AppKit
import Foundation

// MARK: - Unit Tests & CLI Checks

func runUnitTests() -> Int32 {
    func expect(_ cond: Bool, _ msg: String) {
        if !cond {
            fputs("TEST FAILED: \(msg)\n", stderr)
            exit(1)
        }
    }

    // 1. URL parsing
    expect(YouTubeService.parse("https://www.youtube.com/playlist?list=PL_a-1&si=x") == .success(.list("https://www.youtube.com/playlist?list=PL_a-1")), "playlist parse")
    expect(YouTubeService.parse("https://music.youtube.com/watch?v=abcdefghijk&list=PLx") == .success(.list("https://www.youtube.com/playlist?list=PLx")), "music playlist")
    expect(YouTubeService.parse("https://www.youtube.com/watch?v=abcdefghijk&list=RDx") == .success(.list("https://www.youtube.com/watch?v=abcdefghijk&list=RDx")), "mix with video")
    expect(YouTubeService.parse("https://www.youtube.com/playlist?list=RDabcdefghijk") == .success(.list("https://www.youtube.com/watch?v=abcdefghijk&list=RDabcdefghijk")), "mix seed")
    expect(YouTubeService.parse("https://music.youtube.com/playlist?list=RDAMVMabcdefghijk") == .success(.list("https://www.youtube.com/watch?v=abcdefghijk&list=RDAMVMabcdefghijk")), "RDAMVM seed")
    expect(YouTubeService.parse("https://youtu.be/dQw4w9WgXcQ?t=3") == .success(.video("dQw4w9WgXcQ")), "youtu.be")
    expect(YouTubeService.parse("youtube.com/@LofiGirl/videos") == .success(.channel("https://www.youtube.com/@LofiGirl")), "channel handle")
    expect(YouTubeService.parse("sơn tùng mtp") == .success(.search("sơn tùng mtp")), "search text")
    if case .failure = YouTubeService.parse("https://example.com/x") {} else { expect(false, "non-youtube URL must fail") }
    if case .failure = YouTubeService.parse("https://www.youtube.com/playlist?list=WL") {} else { expect(false, "WL must fail") }

    // 2. SHA-256 checksum parsing
    let a = String(repeating: "a", count: 64)
    let b = String(repeating: "b", count: 64)
    expect(Deps.sumFor(text: "\(a)  yt-dlp_linux\n\(b)  yt-dlp_macos\n", file: "yt-dlp_macos") == b, "sha256 unix format")
    let h = String(repeating: "AB", count: 32)
    expect(Deps.sumFor(text: "Hash : \(h)\n", file: "deno.zip") == h.lowercased(), "sha256 powershell format")
    expect(Deps.sumFor(text: "\(a)  f\n\(b)  f\n", file: "f") == nil, "conflicting hashes rejected")

    // 3. Equal-power crossfade
    for i in 0...10 {
        let (ga, gb) = AudioPlayer.equalPowerGains(Float(i) / 10.0)
        expect(abs(ga * ga + gb * gb - 1.0) < 1e-5, "equal power sum of squares")
    }

    // 4. Library JSON compatibility with UTube Rust
    let rustJSON = """
    {"playlists":[{"url":"https://www.youtube.com/playlist?list=PL1","title":"Test","tracks":[{"id":"dQw4w9WgXcQ","title":"Song","artist":"Artist","secs":213}],"synced":1700000000,"hidden":[]}],"channels":[],"plays":{"dQw4w9WgXcQ":[{"id":"dQw4w9WgXcQ","title":"Song","artist":"Artist","secs":213},5]},"volume":80.0,"shuffle":true,"mix":6.0,"resume":{},"height":720,"tone":[7,0,1],"level":true,"wavy":true}
    """.data(using: .utf8)!
    let decoded = try! JSONDecoder().decode(Library.self, from: rustJSON)
    expect(decoded.playlists.count == 1 && decoded.plays["dQw4w9WgXcQ"]?.count == 5 && decoded.tone == [7, 0, 1] && decoded.height == 720, "library.json compat")

    // 5. Logo rendering
    let rgba = LogoRenderer.renderRGBA(size: 32, samplesPerAxis: 2)
    expect(rgba.count == 32 * 32 * 4, "logo RGBA size")

    print("ALL UNIT TESTS PASSED!")
    return 0
}

func runCLICheck(arg: String) -> Int32 {
    let lib = Store.loadLibrary()
    YouTubeService.shared.maxHeight = lib.height
    let t0 = Date()
    let tracks: [Track]
    switch YouTubeService.parse(arg) {
    case .failure(let e): print("FAILED: \(e)"); return 1
    case .success(.search(let q)):
        switch YouTubeService.shared.search(q) {
        case .success(let t): tracks = t
        case .failure(let e): print("FAILED: \(e)"); return 1
        }
    case .success(.video(let id)):
        switch YouTubeService.shared.video(id) {
        case .success(let t): tracks = [t]
        case .failure(let e): print("FAILED: \(e)"); return 1
        }
    case .success(.list(let u)):
        switch YouTubeService.shared.list(u, onPart: { n, t in
            print(String(format: "%d bài sau %.1fs: %@", t.count, Date().timeIntervalSince(t0), n))
        }) {
        case .success(let (_, t)): tracks = t
        case .failure(let e): print("FAILED: \(e)"); return 1
        }
    case .success(.channel(let u)):
        switch YouTubeService.shared.channel(u) {
        case .success(let (n, l)):
            print("channel: \(n), \(l.count) playlists")
            switch YouTubeService.shared.list("\(u)/videos", onPart: { _, _ in }) {
            case .success(let (_, t)): tracks = t
            case .failure(let e): print("FAILED: \(e)"); return 1
            }
        case .failure(let e): print("FAILED: \(e)"); return 1
        }
    }
    print("\(tracks.count) tracks, first: \(String(describing: tracks.first))")
    guard let first = tracks.first else { print("FAILED: không có bài"); return 1 }

    let r0 = Date()
    guard case .success(let audioMedia) = YouTubeService.shared.resolveAudio(first.id) else {
        print("FAILED: không lấy được luồng tiếng"); return 1
    }
    print(String(format: "resolve %.1fs", Date().timeIntervalSince(r0)))
    if case .success(let pic) = YouTubeService.shared.resolvePicture(first.id) {
        print("picture \(pic.size)p")
    }

    let player = AudioPlayer()
    player.setVolume(0.0)
    var sought = false
    var doneCode: Int32? = nil
    let half = Float(first.secs / 2)

    player.onEvent = { ev in
        switch ev {
        case .position(_, let s):
            if s > 3.5 && !sought {
                sought = true
                print(String(format: "played %.1fs, seeking to %.0fs", s, half))
                player.seek(to: half)
            } else if sought && s >= half + 2.5 {
                print(String(format: "PLAYED %.1fs, total %.1fs", s, Date().timeIntervalSince(r0)))
                doneCode = 0
            }
        case .ended:
            print("FAILED: kết thúc quá sớm"); doneCode = 1
        case .failed(_, let e):
            print("FAILED: \(e)"); doneCode = 1
        }
    }

    player.play(gen: 1, media: audioMedia, from: 0, mixSecs: 0)
    let deadline = Date().addingTimeInterval(40)
    while doneCode == nil && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    player.stop(fadeOut: false)
    if let code = doneCode { return code }
    print("FAILED: không phát được trong 40 giây")
    return 1
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController()
    var windowController: MainWindowController?
    var checkVideoPath: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        NSApp.applicationIconImage = LogoRenderer.makeImage(size: 256, paddedForMacIcon: true)

        let wc = MainWindowController(controller: controller)
        self.windowController = wc
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)

        if let videoPath = checkVideoPath {
            runVideoCheck(filePath: videoPath)
        } else {
            controller.startFirstRunSetupIfNeeded()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.finishBeforeQuit()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { windowController?.showWindow(nil) }
        return true
    }

    private func runVideoCheck(filePath: String) {
        controller.watching = true
        controller.videoNote = ""
        windowController?.updateVideoOverlay()
        let t0 = Date()
        controller.video.openLocalFile(
            URL(fileURLWithPath: filePath),
            at: 3.0,
            playing: true,
            onReady: {},
            onError: { err in
                print("Video error: \(err)")
                exit(1)
            }
        )
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let elapsed = Date().timeIntervalSince(t0)
            if elapsed >= 5.0 {
                let ready = self.controller.video.ready
                let err = self.controller.video.error
                let vt = self.controller.video.currentTime()
                print(String(format: "sẵn sàng: %@, lỗi: %@, giây %.2f", String(ready), String(describing: err), vt))
                let ok = ready && err == nil && vt >= 5.5 && vt <= 9.5
                exit(ok ? 0 : 1)
            }
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Ẩn UTube Mac", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Thoát UTube Mac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Sửa")
        editMenu.addItem(withTitle: "Cắt", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Sao chép", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Dán", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Chọn tất cả", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "Cửa sổ")
        winMenu.addItem(withTitle: "Thu nhỏ", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Đóng cửa sổ", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = winMenu
        mainMenu.addItem(winItem)

        NSApp.mainMenu = mainMenu
    }
}

// MARK: - Entry Point

let args = CommandLine.arguments
if args.count >= 2 && args[1] == "--test" {
    exit(runUnitTests())
}
if args.count >= 2 && args[1] == "--check" {
    let query = args.count >= 3 ? args[2] : "lofi"
    exit(runCLICheck(arg: query))
}
if args.count >= 3 && args[1] == "--write-icns" {
    do {
        try LogoRenderer.writeICNS(to: URL(fileURLWithPath: args[2]))
        exit(0)
    } catch {
        fputs("Failed to write icns: \(error)\n", stderr)
        exit(1)
    }
}

let isVideoCheck = args.count >= 3 && args[1] == "--check-video"
if !isVideoCheck && Store.alreadyOpen() {
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
if isVideoCheck { delegate.checkVideoPath = args[2] }
app.delegate = delegate
withExtendedLifetime(delegate) {
    app.run()
}
