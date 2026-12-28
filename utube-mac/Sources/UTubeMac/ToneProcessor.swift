import Foundation
import AVFoundation
import MediaToolbox
import AudioToolbox

/// Thread-safe tone settings shared across audio processing taps.
struct ToneSettings: Equatable {
    var gains: (Float, Float, Float) = (0, 0, 0) // bass, mid, treble in dB (-12..12)
    var level: Bool = false

    static func == (lhs: ToneSettings, rhs: ToneSettings) -> Bool {
        lhs.gains.0 == rhs.gains.0 && lhs.gains.1 == rhs.gains.1 && lhs.gains.2 == rhs.gains.2 && lhs.level == rhs.level
    }
}

final class ToneControl {
    static let shared = ToneControl()
    private let lock = NSLock()
    private var settings = ToneSettings()
    private var volumeLinear: Float = 1.0

    func set(_ s: ToneSettings) {
        lock.lock(); settings = s; lock.unlock()
    }

    func get() -> ToneSettings {
        lock.lock(); defer { lock.unlock() }; return settings
    }

    func setVolume(_ linear: Float) {
        lock.lock(); volumeLinear = linear; lock.unlock()
    }

    func ceiling() -> Float {
        lock.lock(); let v = volumeLinear; lock.unlock()
        return 0.98 / max(0.05, min(1.0, v))
    }
}

/// Real-time RBJ 3-band EQ + BS.1770 K-weighted LUFS loudness leveling + lookahead limiter.
final class ToneDSP {
    private static let aimLUFS: Float = -9.0
    private static let maxCut: Float = 4.0
    private static let maxLift: Float = 9.0
    private static let blockFrames: Int = 256

    private var sampleRate: Float = 44100.0
    private var channels: Int = 2
    private var want = ToneSettings()
    private var nowGains: [Float] = [0, 0, 0]
    private var coefs: [[Float]] = Array(repeating: [1, 0, 0, 0, 0], count: 3)
    private var earCoefs: [[Float]] = Array(repeating: [1, 0, 0, 0, 0], count: 2)
    private var mem: [[(Float, Float)]] = [] // [channel][5 filters]

    private var blocks: [Float] = []
    private var blockHead: Int = 0
    private var powerAccum: Float = 0
    private var countAccum: Int = 0
    private var leftInBlock: Int = 1

    private var autoGainDB: Float = 0
    private var goalGainDB: Float = 0
    private var mul: Float = 1.0
    private var top: Float = 0.98

    // Simple smooth peak limiter
    private var limGain: Float = 1.0
    private var limRelease: Float = 0.0002

    func configure(sampleRate: Float, channels: Int) {
        self.sampleRate = max(8000, sampleRate)
        self.channels = max(1, min(8, channels))
        self.mem = Array(repeating: Array(repeating: (0, 0), count: 5), count: self.channels)
        let tau = Float.pi * 2.0
        let w = tau * 38.0 / self.sampleRate
        let s = sinf(w), c = cosf(w)
        let a0 = 1.0 + s
        let hp: [Float] = [(1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0, (-2 * c) / a0, (1 - s) / a0]
        self.earCoefs = [Self.shelf(low: false, freq: 1680.0, q: 0.707, db: 4.0, rate: self.sampleRate), hp]
        self.limRelease = 1.0 - expf(-1.0 / (0.15 * self.sampleRate))
        self.want = ToneControl.shared.get()
        self.nowGains = [want.gains.0, want.gains.1, want.gains.2]
        self.top = ToneControl.shared.ceiling()
        self.retune()
    }

    private static func shelf(low: Bool, freq: Float, q: Float, db: Float, rate: Float) -> [Float] {
        let a = powf(10.0, db / 40.0)
        let w = Float.pi * 2.0 * min(freq / rate, 0.45)
        let s = sinf(w), c = cosf(w)
        let cs: Float = low ? c : -c
        let ss: Float = low ? 1.0 : -1.0
        let r = 2.0 * sqrtf(a) * s / (2.0 * q)
        let a0 = (a + 1) + (a - 1) * cs + r
        return [
            a * ((a + 1) - (a - 1) * cs + r) / a0,
            ss * 2 * a * ((a - 1) - (a + 1) * cs) / a0,
            a * ((a + 1) - (a - 1) * cs - r) / a0,
            ss * -2 * ((a - 1) + (a + 1) * cs) / a0,
            ((a + 1) + (a - 1) * cs - r) / a0
        ]
    }

    private static func filter(band: Int, db: Float, rate: Float) -> [Float] {
        switch band {
        case 0: return shelf(low: true, freq: 120.0, q: 0.707, db: db, rate: rate)
        case 1:
            let a = powf(10.0, db / 40.0)
            let w = Float.pi * 2.0 * min(1500.0 / rate, 0.45)
            let al = sinf(w) / 1.4
            let c = cosf(w)
            let a0 = 1.0 + al / a
            return [(1 + al * a) / a0, (-2 * c) / a0, (1 - al * a) / a0, (-2 * c) / a0, (1 - al / a) / a0]
        default: return shelf(low: false, freq: 6000.0, q: 0.707, db: db, rate: rate)
        }
    }

    private func retune() {
        for b in 0..<3 {
            coefs[b] = Self.filter(band: b, db: nowGains[b], rate: sampleRate)
        }
    }

    @inline(__always)
    private static func biquad(_ x: Float, _ c: [Float], _ m: inout (Float, Float)) -> Float {
        let o = c[0] * x + m.0
        m = (c[1] * x - c[3] * o + m.1, c[2] * x - c[4] * o)
        return o
    }

    private func addLoudBlock(_ p: Float) {
        if p < 1.17e-7 { return }
        if blocks.count < 1500 {
            blocks.append(p)
        } else {
            blocks[blockHead] = p
            blockHead = (blockHead + 1) % 1500
        }
    }

    private func computeLUFS() -> Float? {
        guard !blocks.isEmpty else { return nil }
        let avgAll = blocks.reduce(0, +) / Float(blocks.count)
        let gate = avgAll * 0.1
        var sum: Float = 0
        var n = 0
        for p in blocks where p >= gate {
            sum += p; n += 1
        }
        guard n > 0 else { return nil }
        return -0.691 + 10.0 * log10f(sum / Float(n))
    }

    private func targetLoudGainDB() -> Float {
        let n = Float(blocks.count)
        let sure = n / (n + 6.0)
        guard let lufs = computeLUFS() else { return 0 }
        return max(-Self.maxCut, min(Self.maxLift, Self.aimLUFS - lufs)) * sure
    }

    private func updateBlockParams() {
        leftInBlock = Self.blockFrames
        want = ToneControl.shared.get()
        let targetGains = [want.gains.0, want.gains.1, want.gains.2]
        var changed = false
        for b in 0..<3 {
            let diff = targetGains[b] - nowGains[b]
            if abs(diff) > 1e-4 {
                nowGains[b] += max(-0.5, min(0.5, diff))
                changed = true
            }
        }
        if changed { retune() }
        let step = 2.0 * Float(Self.blockFrames) / sampleRate
        let goal = want.level ? goalGainDB : 0.0
        autoGainDB += max(-step, min(step, goal - autoGainDB))
        mul = powf(10.0, autoGainDB / 20.0)
        top = ToneControl.shared.ceiling()
    }

    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        let abl = UnsafeMutableAudioBufferListPointer(bufferList)
        let chCount = min(abl.count, channels)
        guard chCount > 0 else { return }

        // Check if non-interleaved float32 buffers (standard from AVPlayer tap)
        let isNonInterleaved = abl.count >= channels && (abl[0].mNumberChannels == 1)
        let blockTarget = Int(0.4 * sampleRate)

        if isNonInterleaved {
            var ptrs: [UnsafeMutablePointer<Float>] = []
            for ch in 0..<chCount {
                guard let mData = abl[ch].mData else { return }
                ptrs.append(mData.assumingMemoryBound(to: Float.self))
            }
            for i in 0..<frameCount {
                leftInBlock -= 1
                if leftInBlock <= 0 { updateBlockParams() }
                var peak: Float = 0
                var ys: [Float] = []
                ys.reserveCapacity(chCount)
                for ch in 0..<chCount {
                    let x = ptrs[ch][i]
                    let e1 = Self.biquad(x, earCoefs[0], &mem[ch][3])
                    let e2 = Self.biquad(e1, earCoefs[1], &mem[ch][4])
                    powerAccum += e2 * e2
                    var y = x
                    for b in 0..<3 {
                        if nowGains[b] == 0 {
                            mem[ch][b] = (0, 0)
                        } else {
                            y = Self.biquad(y, coefs[b], &mem[ch][b])
                        }
                    }
                    y *= mul
                    let a = abs(y)
                    if a > peak { peak = a }
                    ys.append(y)
                }
                countAccum += 1
                if countAccum >= blockTarget {
                    addLoudBlock(powerAccum / Float(countAccum))
                    goalGainDB = targetLoudGainDB()
                    powerAccum = 0
                    countAccum = 0
                }
                let desired: Float = peak > top ? (top / peak) : 1.0
                if desired < limGain {
                    limGain = desired
                } else {
                    limGain += (1.0 - limGain) * limRelease
                }
                for ch in 0..<chCount {
                    ptrs[ch][i] = ys[ch] * limGain
                }
            }
        } else if let mData = abl[0].mData {
            // Interleaved float32 fallback
            let nCh = max(1, Int(abl[0].mNumberChannels))
            let ptr = mData.assumingMemoryBound(to: Float.self)
            for i in 0..<frameCount {
                leftInBlock -= 1
                if leftInBlock <= 0 { updateBlockParams() }
                var peak: Float = 0
                for ch in 0..<min(nCh, channels) {
                    let idx = i * nCh + ch
                    let x = ptr[idx]
                    let e1 = Self.biquad(x, earCoefs[0], &mem[ch][3])
                    let e2 = Self.biquad(e1, earCoefs[1], &mem[ch][4])
                    powerAccum += e2 * e2
                    var y = x
                    for b in 0..<3 {
                        if nowGains[b] == 0 {
                            mem[ch][b] = (0, 0)
                        } else {
                            y = Self.biquad(y, coefs[b], &mem[ch][b])
                        }
                    }
                    y *= mul
                    let a = abs(y)
                    if a > peak { peak = a }
                    ptr[idx] = y
                }
                countAccum += 1
                if countAccum >= blockTarget {
                    addLoudBlock(powerAccum / Float(countAccum))
                    goalGainDB = targetLoudGainDB()
                    powerAccum = 0
                    countAccum = 0
                }
                let desired: Float = peak > top ? (top / peak) : 1.0
                if desired < limGain {
                    limGain = desired
                } else {
                    limGain += (1.0 - limGain) * limRelease
                }
                if limGain < 0.9999 {
                    for ch in 0..<min(nCh, channels) {
                        ptr[i * nCh + ch] *= limGain
                    }
                }
            }
        }
    }

    static func attachAudioMix(to item: AVPlayerItem, audioTrack: AVAssetTrack) {
        let dsp = ToneDSP()
        let retained = Unmanaged.passRetained(dsp).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retained,
            init: { tap, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let ptr = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<ToneDSP>.fromOpaque(ptr).release()
            },
            prepare: { tap, _, processingFormat in
                let dsp = Unmanaged<ToneDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let asbd = processingFormat.pointee
                dsp.configure(sampleRate: Float(asbd.mSampleRate), channels: Int(asbd.mChannelsPerFrame))
            },
            unprepare: { _ in },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                var timeRange = CMTimeRange()
                let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, &timeRange, numberFramesOut)
                guard status == noErr else { return }
                let count = Int(numberFramesOut.pointee)
                guard count > 0 else { return }
                let dsp = Unmanaged<ToneDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                dsp.process(bufferList: bufferListInOut, frameCount: count)
            }
        )
        var tapRef: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tapRef)
        guard status == noErr, let tap = tapRef else {
            Unmanaged<ToneDSP>.fromOpaque(retained).release()
            return
        }
        let params = AVMutableAudioMixInputParameters(track: audioTrack)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
    }
}
