import AppKit
import Foundation

/// Central player & library state machine (1-to-1 parity with UTube Rust).
final class AppController {
    private static let longTrackSecs: UInt32 = 15 * 60

    struct RemovedTrack {
        let track: Track
        let list: (String, Int)?
        let plays: UInt32?
        let queued: Int?
    }

    let audio = AudioPlayer()
    let video = VideoController()
    var lib: Library

    var view: AppView = .home
    var loadingLists = Set<String>()
    var wrongLists: [String: String] = [:]

    var queue: [Track] = []
    var at: Int = 0
    var upcoming: Int = 0
    var history: [Int] = []
    var sourceListURL: String? = nil
    var goneTrackID: String? = nil
    var removed: RemovedTrack? = nil

    var gen: UInt64 = 0
    var playing: Bool = false
    var stopped: Bool = false
    var counted: Bool = false
    var fails: UInt32 = 0
    var prefetching: Bool = false
    var seeking: Float? = nil
    var retried: (String, Float)? = nil
    var cued: (String, StreamMedia)? = nil

    var pos: Float = 0
    var savedPos: Float = 0
    var heardAt = Date()
    var watching: Bool = false
    var isFullscreen: Bool = false
    var videoNote: String = ""
    var statusText: String = ""
    var canUndo: Bool = false
    var setupText: String = ""
    var setupFailed: Bool = false

    private var seed: UInt64 = UInt64(Date().timeIntervalSince1970) | 1
    private var seekTimer: Timer?
    private var undoTimer: Timer?
    private var hintTimer: Timer?
    private var lookTimer: Timer?
    private var warmBusy = 0
    private var toldNowPlaying: (String, Bool, Double, Date)? = nil

    weak var ui: MainWindowController?

    init() {
        var loaded = Store.loadLibrary()
        for i in loaded.playlists.indices where loaded.playlists[i].synced == 0 {
            if case .success(.list(let fixed)) = YouTubeService.parse(loaded.playlists[i].url) {
                loaded.playlists[i].url = fixed
            }
        }
        self.lib = loaded
        applySettings()
        audio.onEvent = { [weak self] ev in self?.handleAudioEvent(ev) }
        audio.setVolume(powf(lib.volume / 100.0, 2))

        HotkeysManager.shared.install { [weak self] key in
            guard let self = self else { return }
            switch key {
            case .toggle: self.togglePlayPause()
            case .play: if !self.playing { self.togglePlayPause() }
            case .pause: if self.playing { self.togglePlayPause() }
            case .next: self.nextTrack()
            case .prev: self.prevTrack()
            case .volUp: self.setVolume(self.lib.volume + 5)
            case .volDown: self.setVolume(self.lib.volume - 5)
            }
        }

        lookTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.periodicTick()
        }
    }

    func startFirstRunSetupIfNeeded() {
        guard Deps.isMissing else {
            setupText = ""
            setupFailed = false
            ui?.updateSetup()
            return
        }
        setupFailed = false
        setupText = "Đang chuẩn bị…"
        ui?.updateSetup()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try Deps.install { msg in
                    DispatchQueue.main.async {
                        self?.setupText = msg
                        self?.ui?.updateSetup()
                    }
                }
                DispatchQueue.main.async {
                    self?.setupText = ""
                    self?.setupFailed = false
                    self?.ui?.updateSetup()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.setupText = error.localizedDescription
                    self?.setupFailed = true
                    self?.ui?.updateSetup()
                }
            }
        }
    }

    func applySettings() {
        YouTubeService.shared.maxHeight = lib.height
        let g = lib.tone.map { Float(max(-12, min(12, $0))) }
        ToneControl.shared.set(ToneSettings(gains: (g[0], g[1], g[2]), level: lib.level))
    }

    func save() {
        do {
            try Store.saveLibrary(lib)
        } catch {
            setStatus("Không lưu được library.json: \(error.localizedDescription)")
        }
    }

    func finishBeforeQuit() {
        dropVideo()
        if let t = currentTrack, t.secs >= Self.longTrackSecs, pos + 60 < Float(t.secs) {
            lib.resume[t.id] = pos
        }
        save()
    }

    // MARK: - Helpers

    var currentTrack: Track? {
        queue.indices.contains(at) ? queue[at] : nil
    }

    var shownListURL: String? {
        if case .list(let u) = view { return u }
        return nil
    }

    func visibleTracks() -> [Track] {
        switch view {
        case .home, .top: return lib.mostPlayed()
        case .list(let u): return lib.playlists.first(where: { $0.url == u })?.tracks ?? []
        case .search(_, let tracks): return tracks
        case .settings: return []
        }
    }

    func upNextTracks() -> [Track] {
        let n = queue.count
        if n < 2 { return [] }
        if lib.shuffle { return [queue[upcoming]] }
        return (1..<min(n, 31)).map { queue[(at + $0) % n] }
    }

    func greeting() -> String {
        switch Store.currentHour() {
        case 5...10: return "Chào buổi sáng"
        case 11...12: return "Chào buổi trưa"
        case 13...17: return "Chào buổi chiều"
        default: return "Chào buổi tối"
        }
    }

    func setStatus(_ text: String) {
        canUndo = false
        statusText = text
        ui?.updateStatus()
    }

    private func nextRandom() -> UInt64 {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        return seed
    }

    private func planNext() {
        let n = max(1, queue.count)
        if lib.shuffle && n > 1 {
            upcoming = (at + 1 + Int(nextRandom() % UInt64(n - 1))) % n
        } else {
            upcoming = (at + 1) % n
        }
        prefetching = false
        ui?.updateQueueAndNowPlaying()
    }

    func currentClock() -> Float {
        if playing && seeking == nil {
            return pos + Float(min(1.0, Date().timeIntervalSince(heardAt)))
        }
        return pos
    }

    // MARK: - Playback

    func start(queue newQueue: [Track], index: Int, source: String?) {
        guard newQueue.indices.contains(index) else { return }
        queue = newQueue
        sourceListURL = source
        goneTrackID = nil
        if let r = removed { removed = RemovedTrack(track: r.track, list: r.list, plays: r.plays, queued: nil) }
        history.removeAll()
        fails = 0
        play(index: index)
    }

    func play(index: Int, mix: Float = 0, from overrideFrom: Float? = nil) {
        var idx = index
        if idx != at, let g = goneTrackID, currentTrack?.id == g {
            goneTrackID = nil
            let k = at
            unqueue(at: k)
            if idx > k { idx -= 1 }
        }
        guard queue.indices.contains(idx) else { return }
        let t = queue[idx]
        at = idx
        gen &+= 1
        counted = false
        playing = true
        stopped = false
        seeking = nil
        seekTimer?.invalidate()
        heardAt = Date()

        let startAt = overrideFrom ?? lib.resume[t.id] ?? 0
        pos = startAt
        savedPos = startAt
        if startAt > 0 { setStatus("Nghe tiếp từ \(formatDuration(UInt32(startAt)))") }

        let cuedMedia: StreamMedia?
        if let c = cued, c.0 == t.id {
            cuedMedia = c.1
            cued = nil
        } else {
            cued = nil
            cuedMedia = nil
        }

        planNext()
        ui?.updateAll()

        if watching {
            dropVideo()
            videoNote = "Đang tải hình…"
            ui?.updateVideoOverlay()
            if cuedMedia != nil { loadVideo() }
        }

        let currentGen = gen
        if mix == 0 || cuedMedia == nil {
            audio.stop(fadeOut: true)
        }
        if let media = cuedMedia {
            audio.play(gen: currentGen, media: media, from: startAt, mixSecs: mix)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let res = Self.resolveWithRetry(id: t.id)
            DispatchQueue.main.async {
                guard let self = self, self.gen == currentGen else { return }
                switch res {
                case .success(let media):
                    self.audio.play(gen: currentGen, media: media, from: startAt, mixSecs: 0)
                    if !self.playing { self.audio.setPaused(true) }
                    if self.watching { self.loadVideo() }
                case .failure(let err):
                    self.handleFailed(err)
                }
            }
        }
    }

    private static func resolveWithRetry(id: String) -> Result<StreamMedia, String> {
        let first = YouTubeService.shared.resolveAudio(id)
        if case .success(let m) = first {
            m.waitUntilAvailable()
            return .success(m)
        }
        if YouTubeService.shared.forget(id) {
            let second = YouTubeService.shared.resolveAudio(id)
            if case .success(let m) = second { m.waitUntilAvailable() }
            return second
        }
        return first
    }

    func hintTrack(_ id: String) {
        hintTimer?.invalidate()
        hintTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
            guard let self = self, self.warmBusy < 2 else { return }
            self.warmBusy += 1
            DispatchQueue.global(qos: .utility).async {
                YouTubeService.shared.warm(id)
                DispatchQueue.main.async { self.warmBusy = max(0, self.warmBusy - 1) }
            }
        }
    }

    private func cueNext() {
        prefetching = true
        guard queue.count >= 2, queue.indices.contains(upcoming) else { return }
        let nextID = queue[upcoming].id
        if cued?.0 == nextID { return }
        cued = nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            if case .success(let media) = Self.resolveWithRetry(id: nextID) {
                DispatchQueue.main.async {
                    guard let self = self, self.queue.indices.contains(self.upcoming), self.queue[self.upcoming].id == nextID else { return }
                    self.cued = (nextID, media)
                }
            }
        }
    }

    private func handleFailed(_ err: String) {
        fails += 1
        if fails >= 3 || queue.count < 2 {
            playing = false
            stopped = true
            setStatus("Đã dừng: \(err)")
            ui?.updatePlaybackBar()
        } else {
            setStatus("Bỏ qua một bài: \(err)")
            let wasPaused = !playing
            nextTrack()
            if wasPaused { togglePlayPause() }
        }
    }

    private func handleBroken(_ err: String) {
        guard let cur = currentTrack else { return }
        if pos <= 0 || (retried?.0 == cur.id && pos < (retried?.1 ?? 0) + 10) {
            handleFailed(err)
            return
        }
        YouTubeService.shared.forget(cur.id)
        retried = (cur.id, pos)
        let wasPaused = !playing
        play(index: at, mix: 0, from: pos)
        setStatus("Bị đứt kết nối, đang nối lại…")
        if wasPaused { togglePlayPause() }
    }

    func nextTrack() {
        guard !queue.isEmpty else { return }
        history.append(at)
        if history.count > 200 { history.removeFirst() }
        play(index: upcoming)
    }

    func prevTrack() {
        if let prev = history.popLast() {
            play(index: prev)
        } else if !queue.isEmpty {
            play(index: at)
        }
    }

    func togglePlayPause() {
        if queue.isEmpty {
            let q = visibleTracks()
            start(queue: q, index: 0, source: shownListURL)
            return
        }
        if !playing && stopped {
            fails = 0
            play(index: at)
            return
        }
        playing.toggle()
        audio.setPaused(!playing)
        heardAt = Date()
        video.sync(audioPos: Double(currentClock()), playing: playing)
        ui?.updatePlaybackBar()
        reportNowPlaying()
    }

    func seek(to seconds: Float) {
        pos = max(0, seconds)
        seeking = pos
        ui?.updateProgressOnly()
        seekTimer?.invalidate()
        seekTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
            guard let self = self, let s = self.seeking else { return }
            self.audio.seek(to: s)
            if self.watching {
                self.video.sync(audioPos: Double(s), playing: self.playing)
            }
        }
    }

    func nudge(delta: Float) {
        guard let t = currentTrack else { return }
        let s = max(0, min(Float(t.secs), currentClock() + delta))
        seek(to: s)
    }

    func setVolume(_ v: Float) {
        lib.volume = max(0, min(100, v))
        audio.setVolume(powf(lib.volume / 100.0, 2))
        ui?.updateVolumeControl()
    }

    func toggleShuffle() {
        lib.shuffle.toggle()
        planNext()
        save()
        ui?.updateAll()
    }

    func cycleMix() {
        switch Int(lib.mix) {
        case 0: lib.mix = 3
        case 1...3: lib.mix = 6
        case 4...6: lib.mix = 10
        default: lib.mix = 0
        }
        setStatus(lib.mix > 0 ? "Mix \(Int(lib.mix)) giây khi chuyển bài" : "Đã tắt mix")
        save()
        ui?.updatePlaybackBar()
    }

    func playQueueItem(offset: Int) {
        guard !queue.isEmpty else { return }
        history.append(at)
        let idx = lib.shuffle ? upcoming : (at + 1 + offset) % queue.count
        play(index: idx)
    }

    private func handleAudioEvent(_ ev: AudioEvent) {
        switch ev {
        case .position(let g, let s) where g == gen:
            if let target = seeking, abs(s - target) > 3.0 { return }
            seeking = nil
            guard let t = currentTrack else { return }
            pos = s
            heardAt = Date()
            if watching { video.sync(audioPos: Double(s), playing: playing) }
            if t.secs >= Self.longTrackSecs && abs(s - savedPos) > 15 {
                savedPos = s
                if s + 60 < Float(t.secs) { lib.resume[t.id] = s } else { lib.resume.removeValue(forKey: t.id) }
                save()
            }
            fails = 0
            ui?.updateProgressOnly()

            if s > 30 && !counted {
                counted = true
                if var existing = lib.plays[t.id] {
                    existing.count += 1
                    existing.track = t
                    lib.plays[t.id] = existing
                } else {
                    lib.plays[t.id] = PlayEntry(track: t, count: 1)
                }
                save()
                if view == .home || view == .top { ui?.updateCenterContent() }
            }
            if s > 5 && !prefetching { cueNext() }
            if playing, lib.mix > 0, queue.indices.contains(upcoming) {
                let next = queue[upcoming]
                let isMusic = t.secs < Self.longTrackSecs && next.secs < Self.longTrackSecs && Float(t.secs) > lib.mix * 3
                if isMusic && s >= Float(t.secs) - lib.mix && cued?.0 == next.id {
                    history.append(at)
                    play(index: upcoming, mix: lib.mix)
                }
            }
        case .ended(let g) where g == gen:
            nextTrack()
        case .failed(let g, let err) where g == gen:
            handleBroken(err)
        default:
            break
        }
    }

    // MARK: - Video

    func toggleWatch() {
        if watching {
            unwatch()
            return
        }
        guard currentTrack != nil else { return }
        watching = true
        videoNote = "Đang tải hình…"
        ui?.updateVideoOverlay()
        loadVideo()
    }

    func unwatch() {
        watching = false
        dropVideo()
        if isFullscreen { setFullscreen(false) }
        ui?.updateVideoOverlay()
        // Reclaim video decoder & buffer memory promptly
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Store.trimMemory() }
    }

    func setFullscreen(_ on: Bool) {
        guard isFullscreen != on else { return }
        isFullscreen = on
        ui?.applyVideoFullscreen(on)
    }

    private func dropVideo() {
        video.close()
    }

    private func loadVideo() {
        dropVideo()
        guard let cur = currentTrack else { return }
        videoNote = "Đang tải hình…"
        ui?.updateVideoOverlay()
        let curGen = gen
        let id = cur.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var res = YouTubeService.shared.resolvePicture(id)
            if case .failure = res, YouTubeService.shared.forget(id) {
                res = YouTubeService.shared.resolvePicture(id)
            }
            if case .success(let m) = res { m.waitUntilAvailable() }
            DispatchQueue.main.async {
                guard let self = self, self.gen == curGen, self.watching else { return }
                switch res {
                case .success(let media):
                    self.video.open(
                        media: media,
                        at: Double(self.currentClock()),
                        playing: self.playing,
                        onReady: { [weak self] in
                            guard let self = self, self.gen == curGen else { return }
                            self.videoNote = ""
                            self.video.sync(audioPos: Double(self.currentClock()), playing: self.playing)
                            self.ui?.updateVideoOverlay()
                        },
                        onError: { [weak self] err in
                            guard let self = self, self.gen == curGen else { return }
                            self.videoNote = err
                            self.ui?.updateVideoOverlay()
                        }
                    )
                case .failure(let err):
                    self.videoNote = err
                    self.ui?.updateVideoOverlay()
                }
            }
        }
    }

    // MARK: - Search / Playlists / Sync / Undo

    func submit(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if watching { unwatch() }
        switch YouTubeService.parse(text) {
        case .failure(let err):
            setStatus(err)
        case .success(.search(let q)):
            setStatus("Đang tìm…")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let r = YouTubeService.shared.search(q)
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    switch r {
                    case .success(let tracks):
                        self.view = .search("Kết quả: \(q)", tracks)
                        self.setStatus("")
                        self.ui?.updateAll()
                    case .failure(let err):
                        self.setStatus(err)
                    }
                }
            }
        case .success(.video(let id)):
            setStatus("Đang mở video…")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let r = YouTubeService.shared.video(id)
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    switch r {
                    case .success(let track):
                        self.view = .search("Video đã dán", [track])
                        self.setStatus("")
                        self.start(queue: [track], index: 0, source: nil)
                        self.ui?.updateAll()
                    case .failure(let err):
                        self.setStatus(err)
                    }
                }
            }
        case .success(.list(let url)):
            if !lib.playlists.contains(where: { $0.url == url }) {
                lib.playlists.append(Playlist(url: url, title: "Playlist mới"))
            }
            view = .list(url)
            ui?.updateAll()
            sync(lists: [url], channels: [])
        case .success(.channel(let url)):
            if lib.channels.contains(url) {
                view = .list("\(url)/videos")
                ui?.updateAll()
            }
            setStatus("Đang lấy playlist của kênh…")
            sync(lists: [], channels: [url])
        }
    }

    func syncAll() {
        let loaded = lib.playlists
            .filter { $0.synced > 0 && !($0.channel != nil && $0.url.hasSuffix("/videos")) }
            .map(\.url)
        sync(lists: loaded, channels: lib.channels)
    }

    func sync(lists rawLists: [String], channels: [String]) {
        var lists = rawLists.filter { !$0.hasPrefix("local:") && loadingLists.insert($0).inserted }
        if lists.isEmpty && channels.isEmpty { return }
        for u in lists { wrongLists.removeValue(forKey: u) }
        ui?.updateAll()
        setStatus("Đang đồng bộ…")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var errors = 0
            var lastErr = ""
            for c in channels {
                switch YouTubeService.shared.channel(c) {
                case .success(let (name, found)):
                    lists.append("\(c)/videos")
                    DispatchQueue.main.async { self?.applyChannel(url: c, name: name, found: found) }
                case .failure(let e):
                    errors += 1; lastErr = e
                }
            }
            for u in lists {
                let res = YouTubeService.shared.list(u) { title, tracks in
                    DispatchQueue.main.async { self?.applyPartialList(url: u, title: title, tracks: tracks) }
                }
                switch res {
                case .success(let (title, tracks)):
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.loadingLists.remove(u)
                        self.wrongLists.removeValue(forKey: u)
                        self.growQueue(for: u, tracks: tracks)
                        if let idx = self.lib.playlists.firstIndex(where: { $0.url == u }) {
                            if !title.isEmpty && self.lib.playlists[idx].channel == nil {
                                self.lib.playlists[idx].title = title
                            }
                            let hidden = Set(self.lib.playlists[idx].hidden)
                            self.lib.playlists[idx].tracks = tracks.filter { !hidden.contains($0.id) }
                            self.lib.playlists[idx].synced = UInt64(Date().timeIntervalSince1970)
                            self.save()
                            self.ui?.updateAll()
                        }
                    }
                case .failure(let e):
                    errors += 1; lastErr = e
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        self.loadingLists.remove(u)
                        self.wrongLists[u] = "Không nạp được danh sách này. Bấm lại vào tên nó để thử lần nữa.\n\(e)"
                        self.ui?.updateAll()
                    }
                }
            }
            DispatchQueue.main.async {
                self?.setStatus(errors == 0 ? "Đã đồng bộ xong." : "\(errors) mục lỗi: \(lastErr)")
            }
        }
    }

    private func applyPartialList(url: String, title: String, tracks: [Track]) {
        guard let idx = lib.playlists.firstIndex(where: { $0.url == url && $0.synced == 0 }) else { return }
        if !title.isEmpty && lib.playlists[idx].channel == nil { lib.playlists[idx].title = title }
        let wasEmpty = lib.playlists[idx].tracks.isEmpty
        let hidden = Set(lib.playlists[idx].hidden)
        lib.playlists[idx].tracks = tracks.filter { !hidden.contains($0.id) }
        growQueue(for: url, tracks: tracks)
        ui?.updateAll()
        if wasEmpty, shownListURL == url, let first = tracks.first {
            hintTrack(first.id)
        }
    }

    private func growQueue(for url: String, tracks: [Track]) {
        guard sourceListURL == url, !queue.isEmpty else { return }
        guard let pl = lib.playlists.first(where: { $0.url == url && $0.synced == 0 }) else { return }
        let hidden = Set(pl.hidden)
        let existing = Set(queue.map(\.id))
        let more = tracks.filter { !hidden.contains($0.id) && !existing.contains($0.id) }
        guard !more.isEmpty else { return }
        queue.append(contentsOf: more)
        planNext()
    }

    private func applyChannel(url: String, name: String, found: [(String, String)]) {
        let videosURL = "\(url)/videos"
        if !lib.channels.contains(url) {
            lib.channels.append(url)
            view = .list(videosURL)
        }
        var all = [(videosURL, "Video mới: \(name)")]
        all.append(contentsOf: found)
        let validURLs = Set(all.map(\.0))
        lib.playlists.removeAll { $0.channel == url && !validURLs.contains($0.url) }
        for (u, t) in all {
            if let idx = lib.playlists.firstIndex(where: { $0.url == u }) {
                lib.playlists[idx].title = t
            } else {
                lib.playlists.append(Playlist(url: u, title: t, channel: url))
            }
        }
        save()
        ui?.updateAll()
    }

    func pickNavigation(_ newView: AppView) {
        if watching { unwatch() }
        setStatus("")
        view = newView
        ui?.updateAll()
        if case .list(let u) = newView,
           let pl = lib.playlists.first(where: { $0.url == u }) {
            let now = UInt64(Date().timeIntervalSince1970)
            if now >= pl.synced + 600 || pl.synced == 0 {
                sync(lists: [u], channels: [])
            }
        }
    }

    func removePlaylist(at index: Int) {
        guard lib.playlists.indices.contains(index) else { return }
        let p = lib.playlists.remove(at: index)
        if let c = p.channel, p.url.hasSuffix("/videos") {
            lib.channels.removeAll { $0 == c }
        }
        if case .list(let u) = view, u == p.url { view = .home }
        save()
        ui?.updateAll()
    }

    func removeTrack(at index: Int, id: String) {
        let shown = visibleTracks()
        guard shown.indices.contains(index), shown[index].id == id else { return }
        let activeQueueIDs = queue.map(\.id).filter { $0 != goneTrackID }
        let same = activeQueueIDs == shown.map(\.id)
        let qIdx = same ? queue.firstIndex(where: { $0.id == id }) : nil

        var removedPlays: UInt32? = nil
        var removedList: (String, Int)? = nil
        switch view {
        case .home, .top:
            removedPlays = lib.plays.removeValue(forKey: id)?.count
        case .list(let u):
            removedList = takeOut(url: u, id: id)
        case .search, .settings:
            return
        }

        var queuedPos: Int? = nil
        if qIdx == at {
            goneTrackID = id
        } else if let k = qIdx {
            unqueue(at: k)
            planNext()
            queuedPos = k
        }
        offerUndo(RemovedTrack(track: shown[index], list: removedList, plays: removedPlays, queued: queuedPos))
    }

    func removeCurrentTrack() {
        guard let track = currentTrack else { return }
        let removedPlays = lib.plays.removeValue(forKey: track.id)?.count
        let removedList = sourceListURL.flatMap { takeOut(url: $0, id: track.id) }
        var queuedPos: Int? = nil
        if queue.count > 1 {
            queuedPos = at
            goneTrackID = track.id
            let wasPaused = !playing
            nextTrack()
            if wasPaused { togglePlayPause() }
        } else {
            clearPlayback()
        }
        offerUndo(RemovedTrack(track: track, list: removedList, plays: removedPlays, queued: queuedPos))
    }

    private func takeOut(url: String, id: String) -> (String, Int)? {
        guard let pIdx = lib.playlists.firstIndex(where: { $0.url == url }),
              let tIdx = lib.playlists[pIdx].tracks.firstIndex(where: { $0.id == id }) else { return nil }
        lib.playlists[pIdx].tracks.remove(at: tIdx)
        if !lib.playlists[pIdx].hidden.contains(id) {
            lib.playlists[pIdx].hidden.append(id)
        }
        return (url, tIdx)
    }

    private func clearPlayback() {
        if watching { unwatch() }
        audio.stop(fadeOut: true)
        gen &+= 1
        seekTimer?.invalidate()
        playing = false; stopped = false; seeking = nil; cued = nil; goneTrackID = nil
        at = 0; upcoming = 0; pos = 0
        queue.removeAll(); history.removeAll()
        ui?.updateAll()
    }

    private func offerUndo(_ r: RemovedTrack) {
        save()
        ui?.updateAll()
        statusText = "Đã gỡ \"\(r.track.title)\""
        canUndo = true
        removed = r
        ui?.updateStatus()
        undoTimer?.invalidate()
        undoTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
            guard let self = self, self.canUndo else { return }
            self.setStatus("")
        }
    }

    func undoRemove() {
        guard let r = removed else { return }
        removed = nil
        undoTimer?.invalidate()
        if let n = r.plays {
            if var e = lib.plays[r.track.id] { e.count += n; lib.plays[r.track.id] = e }
            else { lib.plays[r.track.id] = PlayEntry(track: r.track, count: n) }
        }
        if let (u, i) = r.list, let pIdx = lib.playlists.firstIndex(where: { $0.url == u }) {
            lib.playlists[pIdx].hidden.removeAll { $0 == r.track.id }
            if !lib.playlists[pIdx].tracks.contains(where: { $0.id == r.track.id }) {
                lib.playlists[pIdx].tracks.insert(r.track, at: min(i, lib.playlists[pIdx].tracks.count))
            }
        }
        if goneTrackID == r.track.id { goneTrackID = nil }
        if let k = r.queued, k <= queue.count {
            queue.insert(r.track, at: k)
            if at >= k { at += 1 }
            history = history.map { $0 >= k ? $0 + 1 : $0 }
            planNext()
        }
        save()
        setStatus("Đã trả lại bài.")
        ui?.updateAll()
    }

    private func unqueue(at k: Int) {
        queue.remove(at: k)
        if at > k { at -= 1 }
        history.removeAll { $0 == k }
        history = history.map { $0 > k ? $0 - 1 : $0 }
    }

    // MARK: - Periodic macOS Now Playing & Occlusion Check

    private func periodicTick() {
        ui?.updateWindowLiveliness()
        reportNowPlaying()
    }

    private func reportNowPlaying() {
        guard let t = currentTrack else { return }
        let atSec = Double(currentClock())
        if let prev = toldNowPlaying, prev.0 == t.id, prev.1 == playing {
            let expected = prev.2 + (playing ? Date().timeIntervalSince(prev.3) : 0)
            if abs(expected - atSec) < 3.0 { return }
        }
        HotkeysManager.shared.updateNowPlaying(
            title: t.title, artist: t.artist, duration: Double(t.secs), elapsed: atSec, playing: playing
        )
        toldNowPlaying = (t.id, playing, atSec, Date())
    }
}
