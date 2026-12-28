import AppKit
import QuartzCore

enum Theme {
    static let bg      = NSColor(srgbRed: 0x0d/255.0, green: 0x0b/255.0, blue: 0x0c/255.0, alpha: 1)
    static let panel   = NSColor(srgbRed: 0x18/255.0, green: 0x14/255.0, blue: 0x16/255.0, alpha: 1)
    static let raised  = NSColor(srgbRed: 0x26/255.0, green: 0x20/255.0, blue: 0x23/255.0, alpha: 1)
    static let hover   = NSColor(srgbRed: 0x31/255.0, green: 0x29/255.0, blue: 0x2d/255.0, alpha: 1)
    static let text    = NSColor(srgbRed: 0xf8/255.0, green: 0xf1/255.0, blue: 0xec/255.0, alpha: 1)
    static let muted   = NSColor(srgbRed: 0xa3/255.0, green: 0x97/255.0, blue: 0x9a/255.0, alpha: 1)
    static let subText = NSColor(srgbRed: 0xd8/255.0, green: 0xcc/255.0, blue: 0xc8/255.0, alpha: 1)
    static let rust    = NSColor(srgbRed: 0xff/255.0, green: 0x9a/255.0, blue: 0x5c/255.0, alpha: 1)
    static let rustHi  = NSColor(srgbRed: 0xff/255.0, green: 0xb9/255.0, blue: 0x8c/255.0, alpha: 1)
    static let deep    = NSColor(srgbRed: 0x2b/255.0, green: 0x10/255.0, blue: 0x06/255.0, alpha: 1)
    static let trackBg = NSColor(white: 1.0, alpha: 0.14)
    static let cardBg  = NSColor(white: 1.0, alpha: 0.04)
    static let pillBg  = NSColor(white: 1.0, alpha: 0.10)
    static let pillHi  = NSColor(white: 1.0, alpha: 0.18)
}

func sfIcon(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
}

/// GPU-composited wavy progress bar using CAShapeLayer (zero per-frame CPU pixel buffer allocation).
final class WavyProgressBar: NSView {
    var progress: CGFloat = 0 { didSet { if !scrubbing { updateLayers() } } }
    var isPlaying: Bool = false { didSet { updateAnimationState() } }
    var isWavy: Bool = true { didSet { updateAnimationState() } }
    var isLively: Bool = true { didSet { updateAnimationState() } }
    var hasTrack: Bool = false { didSet { updateLayers() } }

    var onScrub: ((Float) -> Void)?
    var onSeek: ((Float) -> Void)?

    private let trackLayer = CALayer()
    private let waveLayer = CAShapeLayer()
    private let knobLayer = CALayer()
    private var scrubbing = false
    private var scrubFraction: CGFloat = 0
    private var hovered = false
    private var phase: CGFloat = 0
    private var amp: CGFloat = 0
    private var timer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        trackLayer.backgroundColor = Theme.trackBg.cgColor
        trackLayer.cornerRadius = 2
        layer?.addSublayer(trackLayer)

        waveLayer.fillColor = nil
        waveLayer.strokeColor = Theme.rust.cgColor
        waveLayer.lineWidth = 3.5
        waveLayer.lineCap = .round
        waveLayer.lineJoin = .round
        layer?.addSublayer(waveLayer)

        knobLayer.backgroundColor = Theme.rust.cgColor
        knobLayer.cornerRadius = 2
        layer?.addSublayer(knobLayer)

        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { timer?.invalidate() }

    override func layout() {
        super.layout()
        updateLayers()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateLayers() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateLayers() }

    private func fraction(for event: NSEvent) -> CGFloat {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.width > 4 else { return 0 }
        return max(0, min(1, p.x / bounds.width))
    }

    override func mouseDown(with event: NSEvent) {
        guard hasTrack else { return }
        scrubbing = true
        scrubFraction = fraction(for: event)
        onScrub?(Float(scrubFraction))
        updateLayers()
    }

    override func mouseDragged(with event: NSEvent) {
        guard scrubbing else { return }
        scrubFraction = fraction(for: event)
        onScrub?(Float(scrubFraction))
        updateLayers()
    }

    override func mouseUp(with event: NSEvent) {
        guard scrubbing else { return }
        scrubFraction = fraction(for: event)
        scrubbing = false
        progress = scrubFraction
        onSeek?(Float(scrubFraction))
        updateLayers()
    }

    private func updateAnimationState() {
        let shouldRun = isWavy && isPlaying && isLively && !scrubbing
        if shouldRun && timer == nil {
            let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                self?.step()
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !shouldRun && amp <= 0.01 {
            timer?.invalidate()
            timer = nil
            updateLayers()
        } else if !shouldRun && timer == nil {
            // Smoothly flatten back to straight line
            let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                self?.step()
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private func step() {
        let wantAmp: CGFloat = (isWavy && isPlaying && isLively && !scrubbing) ? 1.0 : 0.0
        if wantAmp > amp {
            amp = min(1.0, amp + 0.09)
        } else if wantAmp < amp {
            amp = max(0.0, amp - 0.09)
        }
        if amp > 0.005 {
            phase = (phase + 0.7).truncatingRemainder(dividingBy: 28.0)
            updateLayers()
        } else {
            timer?.invalidate()
            timer = nil
            updateLayers()
        }
    }

    private func updateLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let w = bounds.width
        let h = bounds.height
        let midY = h / 2.0
        let at = scrubbing ? scrubFraction : max(0, min(1, progress))
        let knobX = max(0, (w - 4) * at)

        let rightStart = min(w, knobX + 8)
        trackLayer.frame = CGRect(x: rightStart, y: midY - 2, width: max(0, w - rightStart), height: 4)

        let knobH: CGFloat = (hovered || scrubbing) ? 16 : 13
        knobLayer.isHidden = !hasTrack
        knobLayer.backgroundColor = (hovered || scrubbing) ? Theme.text.cgColor : Theme.rust.cgColor
        knobLayer.frame = CGRect(x: knobX, y: midY - knobH / 2, width: 4, height: knobH)

        let heardW = knobX - 4
        if heardW > 4 {
            let path = CGMutablePath()
            let curAmp = (isWavy && !scrubbing) ? (3.0 * amp) : 0.0
            let k = CGFloat.pi * 2.0 / 28.0
            if curAmp < 0.05 {
                path.move(to: CGPoint(x: 2, y: midY))
                path.addLine(to: CGPoint(x: heardW, y: midY))
            } else {
                let stepX: CGFloat = 2.5
                var x: CGFloat = 2
                var first = true
                while x <= heardW {
                    let y = midY + curAmp * sin((x - phase) * k)
                    if first { path.move(to: CGPoint(x: x, y: y)); first = false }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                    x += stepX
                }
                let endY = midY + curAmp * sin((heardW - phase) * k)
                path.addLine(to: CGPoint(x: heardW, y: endY))
            }
            waveLayer.path = path
            waveLayer.isHidden = false
        } else {
            waveLayer.isHidden = true
        }

        CATransaction.commit()
    }
}

/// Custom flat slider for Volume (0..100, supports scroll wheel) and EQ (-12..12, center detent).
final class FlatSlider: NSView {
    var minValue: CGFloat = 0
    var maxValue: CGFloat = 100
    var centered: Bool = false
    var value: CGFloat = 70 { didSet { updateLayers() } }

    var onChange: ((CGFloat, Bool) -> Void)? // (value, isFinal)

    private let trackBg = CALayer()
    private let centerTick = CALayer()
    private let fillLayer = CALayer()
    private let knob = CALayer()
    private var hovered = false
    private var dragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        trackBg.backgroundColor = Theme.trackBg.cgColor
        trackBg.cornerRadius = 2
        layer?.addSublayer(trackBg)

        centerTick.backgroundColor = NSColor(white: 1, alpha: 0.25).cgColor
        layer?.addSublayer(centerTick)

        fillLayer.backgroundColor = Theme.text.cgColor
        fillLayer.cornerRadius = 2
        layer?.addSublayer(fillLayer)

        knob.backgroundColor = Theme.text.cgColor
        knob.cornerRadius = 6
        layer?.addSublayer(knob)

        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() { super.layout(); updateLayers() }
    override func mouseEntered(with event: NSEvent) { hovered = true; updateLayers() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateLayers() }

    private func valueFrom(_ event: NSEvent) -> CGFloat {
        let x = convert(event.locationInWindow, from: nil).x
        let pad: CGFloat = centered ? 8 : 0
        let span = max(1, bounds.width - pad * 2)
        let frac = max(0, min(1, (x - pad) / span))
        let raw = minValue + frac * (maxValue - minValue)
        return centered ? raw.rounded() : raw
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        value = valueFrom(event)
        onChange?(value, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        value = valueFrom(event)
        onChange?(value, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        value = valueFrom(event)
        onChange?(value, true)
    }

    override func scrollWheel(with event: NSEvent) {
        guard !centered else { super.scrollWheel(with: event); return }
        let delta: CGFloat = event.scrollingDeltaY > 0 ? 5 : (event.scrollingDeltaY < 0 ? -5 : 0)
        guard delta != 0 else { return }
        value = max(minValue, min(maxValue, value + delta))
        onChange?(value, true)
    }

    private func updateLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let w = bounds.width
        let h = bounds.height
        let midY = h / 2.0
        let pad: CGFloat = centered ? 8 : 0
        let span = max(1, w - pad * 2)
        let frac = max(0, min(1, (value - minValue) / max(1e-4, maxValue - minValue)))
        let knobX = pad + span * frac

        trackBg.frame = CGRect(x: 0, y: midY - 2, width: w, height: 4)
        centerTick.isHidden = !centered
        if centered {
            let midX = pad + span * 0.5
            centerTick.frame = CGRect(x: midX - 1, y: midY - 6, width: 2, height: 12)
            fillLayer.backgroundColor = Theme.rust.cgColor
            fillLayer.frame = CGRect(x: min(midX, knobX), y: midY - 2, width: abs(knobX - midX), height: 4)
            knob.isHidden = false
            knob.cornerRadius = 7
            knob.backgroundColor = (hovered || dragging) ? NSColor.white.cgColor : Theme.text.cgColor
            knob.frame = CGRect(x: knobX - 7, y: midY - 7, width: 14, height: 14)
        } else {
            fillLayer.backgroundColor = (hovered || dragging) ? Theme.rust.cgColor : Theme.text.cgColor
            fillLayer.frame = CGRect(x: 0, y: midY - 2, width: knobX, height: 4)
            knob.isHidden = !(hovered || dragging)
            knob.cornerRadius = 6
            knob.backgroundColor = Theme.text.cgColor
            knob.frame = CGRect(x: max(0, min(w - 12, knobX - 6)), y: midY - 6, width: 12, height: 12)
        }

        CATransaction.commit()
    }
}

/// Thumbnail view with rounded corners, music-note placeholder, and async ArtCache loading.
final class ArtView: NSView {
    private let imageView = NSImageView()
    private let iconView = NSImageView()
    private var currentID: String = ""
    private let displaySize: Int

    init(size: Int) {
        self.displaySize = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        layer?.cornerRadius = size > 100 ? 10 : 6
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(srgbRed: 0x2a/255.0, green: 0x22/255.0, blue: 0x25/255.0, alpha: 1).cgColor

        iconView.image = sfIcon("music.note", size: CGFloat(size) * 0.34, weight: .regular)
        iconView.contentTintColor = NSColor(srgbRed: 0x6d/255.0, green: 0x5d/255.0, blue: 0x62/255.0, alpha: 1)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        imageView.imageScaling = .scaleAxesIndependently
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: CGFloat(size)),
            heightAnchor.constraint(equalToConstant: CGFloat(size)),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setCover(_ id: String, onTint: ((NSColor) -> Void)? = nil) {
        if id == currentID && imageView.image != nil {
            onTint?(ArtCache.shared.tint(for: id))
            return
        }
        currentID = id
        imageView.image = nil
        iconView.isHidden = false
        guard !id.isEmpty else {
            onTint?(ArtCache.defaultTint)
            return
        }
        let targetID = id
        ArtCache.shared.load(id: targetID, size: displaySize) { [weak self] img, tint in
            guard let self = self, self.currentID == targetID else { return }
            self.imageView.image = img
            self.iconView.isHidden = (img != nil)
            onTint?(tint)
        }
    }
}
