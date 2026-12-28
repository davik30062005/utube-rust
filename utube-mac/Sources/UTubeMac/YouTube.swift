import Foundation

final class YouTubeService {
    static let shared = YouTubeService()

    struct Streams {
        let track: Track
        let sound: StreamMedia?
        let pictures: [StreamMedia]
        let until: UInt64
    }

    private let lock = NSLock()
    private var maxHeightValue: UInt32 = 1080
    private var updatedOnce = false
    private var knownSlots: [String: Slot] = [:]
    private var usualSlots: [String: Slot] = [:]

    private final class Slot {
        let lock = NSLock()
        var value: Streams?
    }

    var maxHeight: UInt32 {
        get { lock.lock(); defer { lock.unlock() }; return maxHeightValue }
        set { lock.lock(); maxHeightValue = newValue; lock.unlock() }
    }

    // MARK: - URL Parsing

    static func parse(_ text: String) -> Result<UserInput, String> {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var bare = t
        if bare.hasPrefix("https://") { bare.removeFirst(8) }
        else if bare.hasPrefix("http://") { bare.removeFirst(7) }

        let host: String
        let rest: String
        if let slash = bare.firstIndex(of: "/") {
            host = String(bare[..<slash])
            rest = String(bare[bare.index(after: slash)...])
        } else {
            host = bare
            rest = ""
        }
        var normHost = host.lowercased()
        for prefix in ["www.", "m.", "music."] {
            if normHost.hasPrefix(prefix) {
                normHost.removeFirst(prefix.count)
                break
            }
        }
        if t.contains(where: \.isWhitespace) || !(normHost == "youtube.com" || normHost == "youtu.be") {
            if t.hasPrefix("http") { return .failure("Chỉ nhận link YouTube.") }
            return .success(.search(t))
        }

        let path: String
        let rawQuery: String
        if let qIdx = rest.firstIndex(of: "?") {
            path = String(rest[..<qIdx])
            rawQuery = String(rest[rest.index(after: qIdx)...])
        } else {
            path = rest
            rawQuery = ""
        }
        let query = rawQuery.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""

        func queryParam(_ k: String) -> String? {
            let prefix = "\(k)="
            for part in query.split(separator: "&") {
                if part.hasPrefix(prefix) {
                    let val = String(part.dropFirst(prefix.count))
                    if isID(val) { return val }
                }
            }
            return nil
        }

        let seg = path.split(separator: "/").map(String.init)
        var video: String?
        if normHost == "youtu.be", seg.count == 1 {
            video = seg[0]
        } else if seg.count >= 2, ["shorts", "live", "embed"].contains(seg[0]) {
            video = seg[1]
        } else {
            video = queryParam("v")
        }
        if let v = video, !isID(v) { video = nil }

        if let l = queryParam("list") {
            if l == "WL" || l == "LL" {
                return .failure("Danh sách này là riêng tư, cần đăng nhập nên app không lấy được.")
            }
            var seed: String?
            for p in ["RDAMVM", "RDMM", "RD"] {
                if l.hasPrefix(p) {
                    let s = String(l.dropFirst(p.count))
                    if s.count == 11 { seed = s; break }
                }
            }
            if l.hasPrefix("RD"), let v = video ?? seed {
                return .success(.list("https://www.youtube.com/watch?v=\(v)&list=\(l)"))
            }
            return .success(.list("https://www.youtube.com/playlist?list=\(l)"))
        }
        if let v = video {
            return .success(.video(v))
        }
        if let first = seg.first, first.hasPrefix("@"), first.count > 1 {
            return .success(.channel("https://www.youtube.com/\(first)"))
        }
        if seg.count >= 2, ["channel", "c", "user"].contains(seg[0]) {
            return .success(.channel("https://www.youtube.com/\(seg[0])/\(seg[1])"))
        }
        return .failure("Không nhận ra link này. Hãy dán link video, playlist hoặc kênh.")
    }

    static func isID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45 || b == 95
        }
    }

    // MARK: - Process Runner

    private func makeProcess(args: [String]) -> Process {
        let p = Process()
        p.executableURL = Deps.ytdlpPath
        p.arguments = ["--ignore-config", "--no-warnings", "--socket-timeout", "15",
                       "--js-runtimes", "deno:\(Deps.denoPath.path)"] + args
        p.standardInput = FileHandle.nullDevice
        return p
    }

    private func runJSON(_ args: [String]) -> Result<[String: Any], String> {
        let p = makeProcess(args: args)
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do {
            try p.run()
        } catch {
            return .failure("Không chạy được yt-dlp: \(error.localizedDescription)")
        }
        var errData = Data()
        let errGroup = DispatchGroup()
        errGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            errGroup.leave()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        errGroup.wait()

        guard p.terminationStatus == 0 else {
            return .failure(extractReason(errData))
        }
        do {
            guard let obj = try JSONSerialization.jsonObject(with: outData) as? [String: Any] else {
                return .failure("Dữ liệu yt-dlp không đúng định dạng")
            }
            return .success(obj)
        } catch {
            return .failure("Dữ liệu yt-dlp không đọc được: \(error.localizedDescription)")
        }
    }

    private func runEach(_ args: [String], onItem: ([String: Any]) -> Void) -> Result<Void, String> {
        let p = makeProcess(args: args)
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do {
            try p.run()
        } catch {
            return .failure("Không chạy được yt-dlp: \(error.localizedDescription)")
        }
        var errData = Data()
        let errGroup = DispatchGroup()
        errGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            errGroup.leave()
        }

        let fh = outPipe.fileHandleForReading
        var buffer = Data()
        let nl = UInt8(ascii: "\n")
        while true {
            let chunk = fh.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let idx = buffer.firstIndex(of: nl) {
                let lineData = buffer[buffer.startIndex..<idx]
                buffer.removeSubrange(buffer.startIndex...idx)
                if !lineData.isEmpty,
                   let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
                    onItem(obj)
                }
            }
        }
        if !buffer.isEmpty, let obj = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any] {
            onItem(obj)
        }

        p.waitUntilExit()
        errGroup.wait()
        if p.terminationStatus == 0 {
            return .success(())
        }
        return .failure(extractReason(errData))
    }

    private func extractReason(_ stderr: Data) -> String {
        let s = String(data: stderr, encoding: .utf8) ?? ""
        let line = s.split(whereSeparator: \.isNewline).reversed().first { $0.hasPrefix("ERROR") }
            .map(String.init) ?? "yt-dlp báo lỗi không rõ"
        return line.hasPrefix("ERROR: ") ? String(line.dropFirst(7)) : line
    }

    // MARK: - Public API

    private func parseTrack(_ e: [String: Any]) -> Track? {
        let id = (e["id"] as? String) ?? ""
        let title = (e["title"] as? String) ?? ""
        let live = (e["live_status"] as? String)
        if live == "is_live" || live == "is_upcoming" { return nil }
        if !Self.isID(id) || id.count != 11 || title.isEmpty || title == "[Private video]" || title == "[Deleted video]" {
            return nil
        }
        let artist = (e["channel"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (e["uploader"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? ""
        let secs = UInt32(max(0, (e["duration"] as? Double) ?? Double((e["duration"] as? Int) ?? 0)))
        return Track(id: id, title: title, artist: artist, secs: secs)
    }

    func search(_ query: String) -> Result<[Track], String> {
        runJSON(["--flat-playlist", "-J", "--", "ytsearch20:\(query)"]).map { v in
            let entries = (v["entries"] as? [[String: Any]]) ?? []
            return entries.compactMap(parseTrack)
        }
    }

    func list(_ url: String, onPart: (String, [Track]) -> Void) -> Result<(String, [Track]), String> {
        let maxCount = url.hasSuffix("/videos") ? "100" : (url.contains("list=RD") ? "50" : "1000")
        var title = ""
        var tracks: [Track] = []
        var shown = 0
        let r = runEach(["--flat-playlist", "--lazy-playlist", "--yes-playlist", "--playlist-end", maxCount, "-j", "--", url]) { v in
            if title.isEmpty {
                title = (v["playlist_title"] as? String) ?? ""
            }
            guard var t = parseTrack(v) else { return }
            if t.artist.isEmpty {
                t.artist = (v["playlist_channel"] as? String) ?? ""
            }
            tracks.append(t)
            let threshold = shown == 0 ? 12 : shown + 100
            if tracks.count >= threshold {
                shown = tracks.count
                onPart(title, tracks)
            }
        }
        return r.map { (title, tracks) }
    }

    func channel(_ url: String) -> Result<(String, [(String, String)]), String> {
        let first = runJSON(["--flat-playlist", "--playlist-end", "100", "-J", "--", "\(url)/playlists"])
        let v: [String: Any]
        switch first {
        case .success(let obj):
            v = obj
        case .failure(let err) where err.contains("does not have a"):
            switch runJSON(["--flat-playlist", "--playlist-end", "1", "-J", "--", "\(url)/videos"]) {
            case .success(let obj): v = obj
            case .failure(let e2): return .failure(e2)
            }
        case .failure(let err):
            return .failure(err)
        }
        let name = ["channel", "uploader", "title"].compactMap { k -> String? in
            let s = (v[k] as? String) ?? ""
            return s.isEmpty ? nil : s
        }.first ?? ""
        let entries = (v["entries"] as? [[String: Any]]) ?? []
        let found: [(String, String)] = entries.compactMap { e in
            let u = (e["url"] as? String) ?? ""
            let id = (e["id"] as? String) ?? ""
            let t = (e["title"] as? String) ?? ""
            guard u.contains("list="), Self.isID(id) else { return nil }
            return ("https://www.youtube.com/playlist?list=\(id)", t)
        }
        return .success((name, found))
    }

    func video(_ id: String) -> Result<Track, String> {
        remember(id: id, usual: false).map(\.track)
    }

    func resolveAudio(_ id: String) -> Result<StreamMedia, String> {
        remember(id: id, usual: false).flatMap { s in
            s.sound.map(Result.success) ?? .failure("Video này không có luồng tiếng phù hợp")
        }
    }

    func resolvePicture(_ id: String) -> Result<StreamMedia, String> {
        let cap = maxHeight
        return remember(id: id, usual: false).flatMap { s in
            Self.choosePicture(s.pictures, maxHeight: cap).map(Result.success)
                ?? .failure("Video này không có luồng hình phù hợp")
        }
    }

    func spare(for media: StreamMedia) -> StreamMedia? {
        guard !media.usual else { return nil }
        var res = remember(id: media.id, usual: true)
        if case .failure = res {
            Thread.sleep(forTimeInterval: 1.0)
            res = remember(id: media.id, usual: true)
        }
        guard case .success(let streams) = res else { return nil }
        let kSlot = slot(inUsual: false, id: media.id)
        kSlot.lock.lock()
        kSlot.value = streams
        kSlot.lock.unlock()
        let picked = media.size > 0
            ? streams.pictures.first(where: { $0.size == media.size })
            : streams.sound
        picked?.waitUntilAvailable()
        return picked
    }

    func warm(_ id: String) {
        _ = remember(id: id, usual: false)
    }

    @discardableResult
    func forget(_ id: String) -> Bool {
        let uSlot = slot(inUsual: true, id: id)
        uSlot.lock.lock()
        uSlot.value = nil
        uSlot.lock.unlock()

        let kSlot = slot(inUsual: false, id: id)
        kSlot.lock.lock()
        let had = kSlot.value != nil
        kSlot.value = nil
        kSlot.lock.unlock()
        return had
    }

    // MARK: - Stream Resolution & Caching

    private func slot(inUsual: Bool, id: String) -> Slot {
        lock.lock()
        defer { lock.unlock() }
        if inUsual {
            if let existing = usualSlots[id] { return existing }
            let s = Slot(); usualSlots[id] = s; return s
        } else {
            if let existing = knownSlots[id] { return existing }
            let s = Slot(); knownSlots[id] = s; return s
        }
    }

    private func remember(id: String, usual: Bool) -> Result<Streams, String> {
        let s = slot(inUsual: usual, id: id)
        s.lock.lock()
        defer { s.lock.unlock() }

        let now = UInt64(Date().timeIntervalSince1970)
        if let cached = s.value, cached.until > now {
            return .success(cached)
        }
        switch fetchInfo(id: id, skipFast: usual) {
        case .failure(let err):
            return .failure(err)
        case .success(let (v, isUsual)):
            let secs = UInt32(max(0, (v["duration"] as? Double) ?? Double((v["duration"] as? Int) ?? 0)))
            let track = Track(
                id: id,
                title: (v["title"] as? String) ?? "",
                artist: (v["channel"] as? String) ?? (v["uploader"] as? String) ?? "",
                secs: secs
            )
            let sound = Self.bestSound(v, id: id, usual: isUsual)
            let pictures = Self.allPictures(v, id: id, usual: isUsual)
            let allMedia = (sound.map { [$0] } ?? []) + pictures
            let minExp = allMedia.compactMap { Self.expiry($0.url.absoluteString) }.min() ?? (now + 3600)
            let until = minExp > UInt64(track.secs) + 900 ? minExp - UInt64(track.secs) - 900 : now
            let streams = Streams(track: track, sound: sound, pictures: pictures, until: until)
            s.value = streams
            return .success(streams)
        }
    }

    private func fetchInfo(id: String, skipFast: Bool) -> Result<([String: Any], Bool), String> {
        let url = "https://www.youtube.com/watch?v=\(id)"
        if !skipFast {
            if case .success(let v) = runJSON(["--no-playlist", "--extractor-args", "youtube:player_client=visionos;skip=hls,dash", "-J", "--", url]),
               Self.bestSound(v, id: id, usual: false) != nil {
                return .success((v, false))
            }
        }
        switch runJSON(["--no-playlist", "-J", "--", url]) {
        case .success(let v):
            return .success((v, true))
        case .failure(let err):
            let videoProblem = ["Private", "unavailable", "Sign in", "members", "copyright", "country"].contains { err.contains($0) }
            lock.lock()
            let shouldUpdate = !videoProblem && !updatedOnce
            if shouldUpdate { updatedOnce = true }
            lock.unlock()
            if !shouldUpdate { return .failure(err) }
            let upd = makeProcess(args: ["-U"])
            try? upd.run()
            upd.waitUntilExit()
            return runJSON(["--no-playlist", "-J", "--", url]).map { ($0, true) }
        }
    }

    // MARK: - Format Selection

    private static func httpsFormats(_ v: [String: Any]) -> [[String: Any]] {
        ((v["formats"] as? [[String: Any]]) ?? []).filter {
            ($0["protocol"] as? String) == "https" && ($0["url"] as? String) != nil
        }
    }

    private static func makeMedia(_ f: [String: Any], id: String, size: UInt32, usual: Bool) -> StreamMedia? {
        guard let urlStr = f["url"] as? String, let url = URL(string: urlStr) else { return nil }
        var headers: [String: String] = [:]
        if let raw = f["http_headers"] as? [String: Any] {
            for (k, v) in raw {
                if let sv = v as? String { headers[k] = sv }
            }
        }
        let avail = UInt64((f["available_at"] as? Int) ?? (f["available_at"] as? Int64).map(Int.init) ?? 0)
        return StreamMedia(url: url, headers: headers, availableAt: avail, id: id, size: size, usual: usual)
    }

    static func bestSound(_ v: [String: Any], id: String, usual: Bool) -> StreamMedia? {
        let candidates = httpsFormats(v).filter {
            (($0["vcodec"] as? String) ?? "none") == "none" &&
            (($0["acodec"] as? String) ?? "none").hasPrefix("mp4a")
        }
        let best = candidates.max { a, b in
            soundRank(a) < soundRank(b)
        }
        return best.flatMap { makeMedia($0, id: id, size: 0, usual: usual) }
    }

    private static func soundRank(_ f: [String: Any]) -> (Int64, Int, Int, Int64) {
        let fid = (f["format_id"] as? String) ?? ""
        let lang = Int64((f["language_preference"] as? Int) ?? -1)
        let noDRC = fid.contains("drc") ? 0 : 1
        let is140 = fid.hasPrefix("140") ? 1 : 0
        let abr = Int64((f["abr"] as? Double) ?? 0)
        return (lang, noDRC, is140, abr)
    }

    static func allPictures(_ v: [String: Any], id: String, usual: Bool) -> [StreamMedia] {
        var best: [UInt32: ((Int64, Int64), StreamMedia)] = [:]
        for f in httpsFormats(v) {
            guard (codecStr(f, "acodec") == "none") && codecStr(f, "vcodec").hasPrefix("avc1") else { continue }
            guard let h = (f["height"] as? Int).map(UInt32.init) else { continue }
            let w = (f["width"] as? Int).map(UInt32.init) ?? h
            let sz = min(h, w)
            guard sz >= 1 && sz <= 1080 else { continue }
            let rank = (Int64((f["fps"] as? Double) ?? 0), Int64((f["tbr"] as? Double) ?? 0))
            guard let m = makeMedia(f, id: id, size: sz, usual: usual) else { continue }
            if let existing = best[sz] {
                if rank >= existing.0 { best[sz] = (rank, m) }
            } else {
                best[sz] = (rank, m)
            }
        }
        return best.keys.sorted().compactMap { best[$0]?.1 }
    }

    private static func codecStr(_ f: [String: Any], _ k: String) -> String {
        (f[k] as? String) ?? "none"
    }

    static func choosePicture(_ all: [StreamMedia], maxHeight: UInt32) -> StreamMedia? {
        guard !all.isEmpty else { return nil }
        return all.last(where: { $0.size <= maxHeight }) ?? all.first
    }

    static func expiry(_ url: String) -> UInt64? {
        for part in url.split(whereSeparator: { $0 == "?" || $0 == "&" }) {
            if part.hasPrefix("expire=") {
                return UInt64(part.dropFirst(7))
            }
        }
        return nil
    }
}
