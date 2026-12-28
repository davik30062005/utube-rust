import Foundation
import AVFoundation
import Network

/// Converts YouTube fragmented MP4 (DASH m4a/avc1 with `sidx` box) into an in-memory local fMP4 HLS
/// stream on 127.0.0.1 so AVPlayer starts instantly (~0.3s), seeks instantly even on 6-hour mixes,
/// and seamlessly falls back to YouTube's `usual` stream (`spare`) if `visionos` returns HTTP 403.
final class HLSStreamProxy {
    static let shared = HLSStreamProxy()

    struct SidxIndex {
        let initLen: Int
        let segments: [(dur: Double, offset: Int64, length: Int64)]
    }

    private final class Entry {
        var media: StreamMedia
        let isVideo: Bool
        let initData: Data
        let m3u8Data: Data
        let lock = NSLock()

        init(media: StreamMedia, isVideo: Bool, initData: Data, m3u8Data: Data) {
            self.media = media
            self.isVideo = isVideo
            self.initData = initData
            self.m3u8Data = m3u8Data
        }
    }

    private var listener: NWListener?
    private var port: UInt16 = 0
    private let queue = DispatchQueue(label: "utube.hls.proxy", attributes: .concurrent)
    private let stateLock = NSLock()
    private var entries: [String: Entry] = [:]
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private init() {
        startListenerIfNeeded()
    }

    private func startListenerIfNeeded() {
        stateLock.lock()
        if listener != nil && port > 0 { stateLock.unlock(); return }
        stateLock.unlock()

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0)
        guard let l = try? NWListener(using: params) else { return }

        let sem = DispatchSemaphore(value: 0)
        var boundPort: UInt16 = 0
        l.stateUpdateHandler = { state in
            switch state {
            case .ready:
                boundPort = l.port?.rawValue ?? 0
                sem.signal()
            case .failed, .cancelled:
                sem.signal()
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] conn in self?.handleConnection(conn) }
        l.start(queue: queue)
        _ = sem.wait(timeout: .now() + 2.0)

        stateLock.lock()
        self.listener = l
        self.port = boundPort
        stateLock.unlock()
    }

    /// Registers a YouTube DASH stream and returns `(AVPlayerItem, optionalTokenToUnregister)`.
    /// Runs blocking network fetch for the first 256-512 KB (`ftyp+moov+sidx`) — call off main thread.
    func prepareItem(media rawMedia: StreamMedia, isVideo: Bool) -> (AVPlayerItem, String?) {
        startListenerIfNeeded()
        stateLock.lock(); let curPort = self.port; stateLock.unlock()

        var media = rawMedia
        media.waitUntilAvailable()
        let dbg = ProcessInfo.processInfo.environment["UTUBE_DEBUG"] != nil
        if dbg { fputs("[HLS] prepareItem port=\(curPort) url=\(media.url.host ?? "")\n", stderr) }
        if curPort > 0, let (headData, updatedMedia) = fetchHead(media: media) {
            media = updatedMedia
            if let idx = Self.parseSidx(headData) {
                if dbg { fputs("[HLS] sidx ok: init=\(idx.initLen) segs=\(idx.segments.count)\n", stderr) }
                let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
                let maxDur = Int(ceil(idx.segments.map(\.dur).max() ?? 10))
                let ext = isVideo ? "m4v" : "m4s"
                var lines = [
                    "#EXTM3U",
                    "#EXT-X-VERSION:7",
                    "#EXT-X-TARGETDURATION:\(max(1, maxDur))",
                    "#EXT-X-MEDIA-SEQUENCE:0",
                    "#EXT-X-PLAYLIST-TYPE:VOD",
                    "#EXT-X-MAP:URI=\"http://127.0.0.1:\(curPort)/\(token)/init.mp4\""
                ]
                for s in idx.segments {
                    lines.append(String(format: "#EXTINF:%.6f,", s.dur))
                    lines.append("http://127.0.0.1:\(curPort)/\(token)/seg/\(s.offset)/\(s.length).\(ext)")
                }
                lines.append("#EXT-X-ENDLIST")
                let m3u8 = lines.joined(separator: "\n").data(using: .utf8)!
                let initData = headData.prefix(idx.initLen)

                let entry = Entry(media: media, isVideo: isVideo, initData: initData, m3u8Data: m3u8)
                stateLock.lock()
                entries[token] = entry
                stateLock.unlock()

                let url = URL(string: "http://127.0.0.1:\(curPort)/\(token)/playlist.m3u8")!
                let item = AVPlayerItem(url: url)
                item.preferredForwardBufferDuration = isVideo ? 3.0 : 5.0
                return (item, token)
            }
        }

        // Fallback: direct AVURLAsset for non-sidx / progressive streams
        let asset = AVURLAsset(url: media.url, options: ["AVURLAssetHTTPHeaderFieldsKey": media.headers])
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = isVideo ? 3.0 : 5.0
        return (item, nil)
    }

    func unregister(_ token: String?) {
        guard let token = token else { return }
        stateLock.lock()
        entries.removeValue(forKey: token)
        stateLock.unlock()
    }

    // MARK: - Range Fetch & 403 Fallback

    private func fetchHead(media: StreamMedia) -> (Data, StreamMedia)? {
        var cur = media
        // 256 KB covers ftyp+moov+sidx for videos up to ~5 hours; retry 512 KB if sidx is huge
        for size in [262_144, 524_288] {
            let res = fetchRange(media: &cur, start: 0, end: Int64(size - 1))
            guard let data = res else { return nil }
            if Self.parseSidx(data) != nil || data.count < size {
                return (data, cur)
            }
        }
        return nil
    }

    private func fetchRange(media: inout StreamMedia, start: Int64, end: Int64) -> Data? {
        for attempt in 0..<4 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25 * Double(attempt)) }
            let (data, status) = singleRangeRequest(media: media, start: start, end: end)
            if let d = data { return d }
            if status == 403 {
                if let spare = YouTubeService.shared.spare(for: media) {
                    media = spare
                    let (d2, _) = singleRangeRequest(media: media, start: start, end: end)
                    if let d2 = d2 { return d2 }
                }
                return nil
            }
            if status == 404 || status == 410 { return nil }
        }
        return nil
    }

    private func singleRangeRequest(media: StreamMedia, start: Int64, end: Int64) -> (Data?, Int) {
        var req = URLRequest(url: media.url)
        for (k, v) in media.headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")

        let sem = DispatchSemaphore(value: 0)
        var outData: Data?
        var outStatus = -1
        session.dataTask(with: req) { data, resp, _ in
            defer { sem.signal() }
            if let http = resp as? HTTPURLResponse {
                outStatus = http.statusCode
                if (200..<300).contains(http.statusCode), let data = data, !data.isEmpty {
                    outData = data
                }
            }
        }.resume()
        sem.wait()
        return (outData, outStatus)
    }

    // MARK: - Loopback HTTP Handler

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self = self,
                  let data = data,
                  let reqText = String(data: data, encoding: .utf8),
                  let firstLine = reqText.split(separator: "\r\n", maxSplits: 1).first else {
                conn.cancel(); return
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2 else { conn.cancel(); return }
            let path = String(parts[1])
            let segs = path.split(separator: "/").map(String.init)
            guard segs.count >= 2 else {
                self.sendResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let token = segs[0]
            self.stateLock.lock()
            let entry = self.entries[token]
            self.stateLock.unlock()
            guard let entry = entry else {
                self.sendResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }

            let mime = entry.isVideo ? "video/mp4" : "audio/mp4"
            if segs[1] == "playlist.m3u8" {
                self.sendResponse(conn, status: "200 OK", contentType: "application/vnd.apple.mpegurl", body: entry.m3u8Data)
            } else if segs[1] == "init.mp4" {
                self.sendResponse(conn, status: "200 OK", contentType: mime, body: entry.initData)
            } else if segs[1] == "seg", segs.count == 4,
                      let off = Int64(segs[2]),
                      let len = Int64(segs[3].split(separator: ".").first.map(String.init) ?? "") {
                self.serveSegment(conn: conn, entry: entry, offset: off, length: len, mime: mime)
            } else {
                self.sendResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data())
            }
        }
    }

    private func serveSegment(conn: NWConnection, entry: Entry, offset: Int64, length: Int64, mime: String) {
        entry.lock.lock()
        var media = entry.media
        entry.lock.unlock()

        let data = fetchRange(media: &media, start: offset, end: offset + length - 1)
        if media.url != entry.media.url {
            entry.lock.lock()
            entry.media = media
            entry.lock.unlock()
        }
        if let d = data {
            sendResponse(conn, status: "200 OK", contentType: mime, body: d)
        } else {
            sendResponse(conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data())
        }
    }

    private func sendResponse(_ conn: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var resp = Data(header.utf8)
        resp.append(body)
        conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
    }

    // MARK: - MP4 sidx Parser

    static func parseSidx(_ data: Data) -> SidxIndex? {
        let bytes = [UInt8](data)
        func u32(_ p: Int) -> UInt32? {
            guard p + 4 <= bytes.count else { return nil }
            return (UInt32(bytes[p]) << 24) | (UInt32(bytes[p+1]) << 16) | (UInt32(bytes[p+2]) << 8) | UInt32(bytes[p+3])
        }
        func u64(_ p: Int) -> UInt64? {
            guard let hi = u32(p), let lo = u32(p+4) else { return nil }
            return (UInt64(hi) << 32) | UInt64(lo)
        }
        var p = 0
        var initEnd = 0
        while p + 8 <= bytes.count {
            guard let sz = u32(p).map(Int.init), sz >= 8 else { return nil }
            let tag = String(bytes: bytes[p+4..<p+8], encoding: .ascii)
            if tag == "moov" {
                initEnd = p + sz
            } else if tag == "sidx" {
                guard p + sz <= bytes.count else { return nil } // sidx truncated, need larger head fetch
                guard p + 28 <= bytes.count, let scale = u32(p + 16), scale > 0 else { return nil }
                let version = bytes[p + 8]
                let firstOffset: UInt64
                var q: Int
                if version == 0 {
                    guard let fo = u32(p + 24) else { return nil }
                    firstOffset = UInt64(fo); q = p + 28
                } else {
                    guard let fo = u64(p + 28) else { return nil }
                    firstOffset = fo; q = p + 36
                }
                guard let countRaw = u32(q) else { return nil }
                let count = Int(countRaw & 0xffff)
                q += 4
                var at = Int64(p + sz) + Int64(firstOffset)
                var segs: [(Double, Int64, Int64)] = []
                segs.reserveCapacity(count)
                for _ in 0..<count {
                    guard let refSizeRaw = u32(q), let subDur = u32(q + 4) else { break }
                    let len = Int64(refSizeRaw & 0x7fff_ffff)
                    let dur = Double(subDur) / Double(scale)
                    segs.append((dur, at, len))
                    at += len
                    q += 12
                }
                if initEnd > 0 && !segs.isEmpty {
                    return SidxIndex(initLen: initEnd, segments: segs)
                }
                return nil
            }
            p += sz
        }
        return nil
    }
}
