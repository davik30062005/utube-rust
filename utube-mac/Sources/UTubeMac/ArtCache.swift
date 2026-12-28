import AppKit
import CoreGraphics

/// Low-RAM thumbnail cache (5 MB NSCache limit) with 16:9 center-crop and dominant tint color extraction.
final class ArtCache {
    static let shared = ArtCache()

    private let imageCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 5 * 1024 * 1024 // 5 MB max, auto-evicted under macOS memory pressure
        return c
    }()
    private var tints: [String: NSColor] = [:]
    private var inFlight: [String: [(NSImage?, NSColor) -> Void]] = [:]
    private let lock = NSLock()
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: cfg)
    }()

    static let defaultTint = NSColor(srgbRed: 0x1c / 255.0, green: 0x3a / 255.0, blue: 0x40 / 255.0, alpha: 1.0)

    func tint(for id: String) -> NSColor {
        lock.lock(); defer { lock.unlock() }
        return tints[id] ?? Self.defaultTint
    }

    func load(id: String, size: Int, completion: @escaping (NSImage?, NSColor) -> Void) {
        guard !id.isEmpty else {
            completion(nil, Self.defaultTint)
            return
        }
        let scale = Int((NSScreen.main?.backingScaleFactor ?? 2.0).rounded())
        let px = max(32, size * min(scale, 2))
        let key = "\(id)@\(px)" as NSString

        if let cached = imageCache.object(forKey: key) {
            completion(cached, tint(for: id))
            return
        }

        let keyStr = key as String
        lock.lock()
        if inFlight[keyStr] != nil {
            inFlight[keyStr]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[keyStr] = [completion]
        lock.unlock()

        let variants = px > 180 ? ["sddefault", "hqdefault"] : ["mqdefault"]
        fetchVariants(id: id, variants: variants, index: 0, px: px, keyStr: keyStr)
    }

    private func fetchVariants(id: String, variants: [String], index: Int, px: Int, keyStr: String) {
        guard index < variants.count,
              let url = URL(string: "https://i.ytimg.com/vi/\(id)/\(variants[index]).jpg") else {
            finish(keyStr: keyStr, image: nil, tint: Self.defaultTint)
            return
        }
        session.dataTask(with: url) { [weak self] data, resp, _ in
            guard let self = self else { return }
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let data = data,
               let (img, tint) = Self.processImage(data: data, px: px) {
                self.imageCache.setObject(img, forKey: keyStr as NSString, cost: px * px * 4)
                self.lock.lock(); self.tints[id] = tint; self.lock.unlock()
                self.finish(keyStr: keyStr, image: img, tint: tint)
            } else {
                self.fetchVariants(id: id, variants: variants, index: index + 1, px: px, keyStr: keyStr)
            }
        }.resume()
    }

    private func finish(keyStr: String, image: NSImage?, tint: NSColor) {
        lock.lock()
        let callbacks = inFlight.removeValue(forKey: keyStr) ?? []
        lock.unlock()
        DispatchQueue.main.async {
            for cb in callbacks { cb(image, tint) }
        }
    }

    private static func processImage(data: Data, px: Int) -> (NSImage, NSColor)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cg.width, h = cg.height
        let side = min(h, w * 9 / 16)
        guard side > 0 else { return nil }
        let cropRect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
        guard let cropped = cg.cropping(to: cropRect) else { return nil }

        let cs = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: px * px * 4)
        guard let ctx = CGContext(
            data: &pixels, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: px, height: px))
        guard let resized = ctx.makeImage() else { return nil }

        // Extract dominant vibrant tint color (sampled every 4 pixels for speed)
        var sr: Float = 0, sg: Float = 0, sb: Float = 0, total: Float = 0
        let strideStep = max(1, (px * px) / 512)
        var i = 0
        while i < px * px {
            let idx = i * 4
            let r = Float(pixels[idx]), g = Float(pixels[idx + 1]), b = Float(pixels[idx + 2])
            let hi = max(r, max(g, b)), lo = min(r, min(g, b))
            let weight = 1.0 + (hi - lo) * (hi - lo) / 60.0
            sr += r * weight; sg += g * weight; sb += b * weight; total += weight
            i += strideStep
        }
        let avgR = sr / max(total, 1), avgG = sg / max(total, 1), avgB = sb / max(total, 1)
        let k = 105.0 / max(40.0, max(avgR, max(avgG, avgB)))
        let tint = NSColor(
            srgbRed: CGFloat(min(255, avgR * k) / 255.0),
            green: CGFloat(min(255, avgG * k) / 255.0),
            blue: CGFloat(min(255, avgB * k) / 255.0),
            alpha: 1.0
        )
        let img = NSImage(cgImage: resized, size: NSSize(width: px, height: px))
        return (img, tint)
    }

    func purge() {
        imageCache.removeAllObjects()
    }
}
