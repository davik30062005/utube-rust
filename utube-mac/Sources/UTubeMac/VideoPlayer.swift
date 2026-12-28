import AppKit
import AVFoundation

/// Passthrough NSView hosting an AVPlayerLayer for hardware-accelerated H.264 playback.
final class VideoStageView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer = playerLayer
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil // let clicks/double-clicks fall through to theater overlay
    }
}

/// Manages muted AVPlayer for video synced tightly to the audio clock (using local fMP4 HLS proxy for instant start/seek).
final class VideoController {
    private var player: AVPlayer?
    private var item: AVPlayerItem?
    private var proxyToken: String?
    private var openSeq: UInt64 = 0
    private var statusObs: NSKeyValueObservation?
    private weak var stageView: VideoStageView?
    private var currentRate: Float = 0
    private var errorMessage: String?
    private var isReadyFlag = false
    private var seeking = false

    func attach(to view: VideoStageView) {
        stageView = view
        view.playerLayer.player = player
    }

    func open(media: StreamMedia, at startSeconds: Double, playing: Bool, onReady: @escaping () -> Void, onError: @escaping (String) -> Void) {
        close()
        openSeq &+= 1
        let seq = openSeq
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (it, token) = HLSStreamProxy.shared.prepareItem(media: media, isVideo: true)
            DispatchQueue.main.async {
                guard let self = self, self.openSeq == seq else {
                    HLSStreamProxy.shared.unregister(token)
                    return
                }
                self.openPreparedItem(it, token: token, at: startSeconds, playing: playing, onReady: onReady, onError: onError)
            }
        }
    }

    func openLocalFile(_ url: URL, at startSeconds: Double, playing: Bool, onReady: @escaping () -> Void, onError: @escaping (String) -> Void) {
        close()
        let it = AVPlayerItem(url: url)
        it.preferredForwardBufferDuration = 3.0
        openPreparedItem(it, token: nil, at: startSeconds, playing: playing, onReady: onReady, onError: onError)
    }

    private func openPreparedItem(_ it: AVPlayerItem, token: String?, at startSeconds: Double, playing: Bool, onReady: @escaping () -> Void, onError: @escaping (String) -> Void) {
        let pl = AVPlayer(playerItem: it)
        pl.isMuted = true
        pl.automaticallyWaitsToMinimizeStalling = false
        self.item = it
        self.proxyToken = token
        self.player = pl
        self.isReadyFlag = false
        self.errorMessage = nil
        self.currentRate = 0
        self.stageView?.playerLayer.player = pl

        self.statusObs = it.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self, self.item === item else { return }
                switch item.status {
                case .readyToPlay:
                    let target = CMTime(seconds: max(0, startSeconds), preferredTimescale: 600)
                    self.seeking = true
                    pl.seek(to: target, toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)) { [weak self] _ in
                        DispatchQueue.main.async {
                            guard let self = self, self.player === pl else { return }
                            self.seeking = false
                            self.isReadyFlag = true
                            self.currentRate = playing ? 1.0 : 0.0
                            pl.rate = self.currentRate
                            onReady()
                        }
                    }
                case .failed:
                    let msg = item.error?.localizedDescription ?? "Không giải mã được video"
                    self.errorMessage = msg
                    onError(msg)
                default:
                    break
                }
            }
        }
    }

    func sync(audioPos: Double, playing: Bool) {
        guard let pl = player, isReadyFlag, !seeking else { return }
        let vt = pl.currentTime().seconds
        guard vt.isFinite else { return }
        let drift = audioPos - vt
        var rate: Float = playing ? 1.0 : 0.0

        if abs(drift) > 0.4 {
            seeking = true
            let target = CMTime(seconds: max(0, audioPos), preferredTimescale: 600)
            pl.seek(to: target, toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self = self, self.player === pl else { return }
                    self.seeking = false
                    pl.rate = playing ? 1.0 : 0.0
                    self.currentRate = pl.rate
                }
            }
            return
        } else if playing && (abs(drift) > 0.06 || ((currentRate - 1.0) * Float(drift) > 0 && currentRate > 0 && abs(drift) > 0.02)) {
            rate = drift > 0 ? 1.05 : 0.95
        }
        if rate != currentRate {
            pl.rate = rate
            currentRate = rate
        }
    }

    func pause() {
        currentRate = 0
        player?.rate = 0
    }

    func currentTime() -> Double {
        player?.currentTime().seconds ?? 0
    }

    var ready: Bool { isReadyFlag }
    var error: String? { errorMessage }

    func close() {
        openSeq &+= 1
        statusObs?.invalidate()
        statusObs = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        stageView?.playerLayer.player = nil
        HLSStreamProxy.shared.unregister(proxyToken)
        proxyToken = nil
        player = nil
        item = nil
        isReadyFlag = false
        seeking = false
        currentRate = 0
    }
}
