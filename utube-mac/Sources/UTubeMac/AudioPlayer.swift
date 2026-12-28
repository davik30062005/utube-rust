import Foundation
import AVFoundation

enum AudioEvent {
    case position(UInt64, Float)
    case ended(UInt64)
    case failed(UInt64, String)
}

/// Native macOS audio player using AVPlayer + local fMP4 HLS proxy + MTAudioProcessingTap with equal-power crossfade.
final class AudioPlayer {
    var onEvent: ((AudioEvent) -> Void)?

    private struct Active {
        let gen: UInt64
        let media: StreamMedia
        let proxyToken: String?
        let player: AVPlayer
        let item: AVPlayerItem
        var statusObs: NSKeyValueObservation?
        var endObs: NSObjectProtocol?
        var failObs: NSObjectProtocol?
    }

    private struct Fade {
        let old: Active
        let start: Date
        let duration: Double
        let wasVolume: Float
    }

    private var current: Active?
    private var fade: Fade?
    private var pendingGen: UInt64 = 0
    private var targetVolume: Float = 0.49
    private var paused: Bool = false
    private var tickTimer: Timer?
    private var lastPosReport = Date.distantPast

    init() {
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.tickTimer = timer
    }

    deinit {
        tickTimer?.invalidate()
        stop(fadeOut: false)
    }

    func play(gen: UInt64, media: StreamMedia, from secs: Float, mixSecs: Float) {
        pendingGen = gen
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (item, token) = HLSStreamProxy.shared.prepareItem(media: media, isVideo: false)
            DispatchQueue.main.async {
                guard let self = self, self.pendingGen == gen else {
                    HLSStreamProxy.shared.unregister(token)
                    return
                }
                self.startPrepared(gen: gen, media: media, item: item, token: token, from: secs, mixSecs: mixSecs)
            }
        }
    }

    private func startPrepared(gen: UInt64, media: StreamMedia, item: AVPlayerItem, token: String?, from secs: Float, mixSecs: Float) {
        if mixSecs > 0, let old = current {
            cleanupObservers(old)
            fade = Fade(old: old, start: Date(), duration: Double(mixSecs), wasVolume: old.player.volume)
            current = nil
        } else if let old = current {
            if !paused && mixSecs == 0 {
                cleanupObservers(old)
                fade = Fade(old: old, start: Date(), duration: 0.35, wasVolume: old.player.volume)
                current = nil
            } else {
                teardown(old)
                current = nil
            }
        }

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = (mixSecs > 0 && fade != nil) ? 0.0 : targetVolume

        var active = Active(gen: gen, media: media, proxyToken: token, player: player, item: item)

        var tapAttached = false
        let dbg = ProcessInfo.processInfo.environment["UTUBE_DEBUG"] != nil
        active.statusObs = item.observe(\.status, options: [.new, .initial]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self = self, self.current?.gen == gen else { return }
                if dbg { fputs("[AUDIO] status=\(it.status.rawValue) err=\(String(describing: it.error)) tracks=\(it.tracks.count)\n", stderr) }
                if it.status == .readyToPlay && !tapAttached {
                    tapAttached = true
                    if let track = it.tracks.compactMap(\.assetTrack).first(where: { $0.mediaType == .audio }) {
                        if dbg { fputs("[AUDIO] attaching audioMix to track \(track.trackID)\n", stderr) }
                        ToneDSP.attachAudioMix(to: it, audioTrack: track)
                    }
                } else if it.status == .failed {
                    let msg = it.error?.localizedDescription ?? "Không phát được luồng âm thanh"
                    self.teardown(self.current!)
                    self.current = nil
                    self.onEvent?(.failed(gen, msg))
                }
            }
        }
        active.endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self = self, self.current?.gen == gen else { return }
            self.teardown(self.current!)
            self.current = nil
            self.onEvent?(.ended(gen))
        }
        active.failObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            guard let self = self, self.current?.gen == gen else { return }
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "Luồng nhạc bị gián đoạn"
            self.teardown(self.current!)
            self.current = nil
            self.onEvent?(.failed(gen, err))
        }

        current = active
        paused = false

        if secs > 0.5 {
            let target = CMTime(seconds: Double(secs), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: CMTime(seconds: 0.25, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.25, preferredTimescale: 600)) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self = self, self.current?.gen == gen else { return }
                    if !self.paused { player.play() }
                }
            }
        } else {
            player.play()
        }
    }

    func setPaused(_ p: Bool) {
        paused = p
        if let f = fade {
            teardown(f.old)
            fade = nil
        }
        guard let cur = current else { return }
        cur.player.volume = targetVolume
        if p { cur.player.pause() } else { cur.player.play() }
    }

    func setVolume(_ linear: Float) {
        targetVolume = max(0, min(1, linear))
        ToneControl.shared.setVolume(targetVolume)
        if fade == nil {
            current?.player.volume = targetVolume
        }
    }

    func seek(to secs: Float) {
        guard let cur = current else { return }
        let clamped = max(0, Double(secs))
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        cur.player.seek(to: target, toleranceBefore: CMTime(seconds: 0.15, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.15, preferredTimescale: 600)) { [weak self] finished in
            DispatchQueue.main.async {
                guard let self = self, self.current?.gen == cur.gen, finished else { return }
                self.onEvent?(.position(cur.gen, Float(clamped)))
            }
        }
    }

    func stop(fadeOut: Bool = true) {
        pendingGen &+= 1
        if let f = fade {
            teardown(f.old)
            fade = nil
        }
        guard let old = current else { return }
        current = nil
        if fadeOut && !paused {
            cleanupObservers(old)
            fade = Fade(old: old, start: Date(), duration: 0.35, wasVolume: old.player.volume)
        } else {
            teardown(old)
        }
    }

    static func equalPowerGains(_ t: Float) -> (Float, Float) {
        let a = max(0, min(1, t)) * (.pi / 2)
        return (cosf(a), sinf(a))
    }

    private func tick() {
        if let f = fade {
            let k = Float(Date().timeIntervalSince(f.start) / max(0.05, f.duration))
            let (a, b) = Self.equalPowerGains(k)
            f.old.player.volume = f.wasVolume * a
            if f.duration > 1.0 {
                current?.player.volume = targetVolume * b
            }
            if k >= 1.0 {
                teardown(f.old)
                fade = nil
                current?.player.volume = targetVolume
            }
        }

        guard let cur = current, !paused else { return }
        let now = Date()
        guard now.timeIntervalSince(lastPosReport) >= 0.45 else { return }
        lastPosReport = now
        let t = cur.player.currentTime().seconds
        if t.isFinite && t >= 0 && cur.player.rate > 0 {
            onEvent?(.position(cur.gen, Float(t)))
        }
    }

    private func cleanupObservers(_ a: Active) {
        a.statusObs?.invalidate()
        if let o = a.endObs { NotificationCenter.default.removeObserver(o) }
        if let o = a.failObs { NotificationCenter.default.removeObserver(o) }
    }

    private func teardown(_ a: Active) {
        cleanupObservers(a)
        a.player.pause()
        a.player.replaceCurrentItem(with: nil)
        HLSStreamProxy.shared.unregister(a.proxyToken)
    }
}
