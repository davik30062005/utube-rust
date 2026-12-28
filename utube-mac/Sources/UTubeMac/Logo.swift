import AppKit
import CoreGraphics

enum LogoRenderer {
    private static func segment(_ p: (Float, Float), _ a: (Float, Float), _ b: (Float, Float)) -> Float {
        let d = (b.0 - a.0, b.1 - a.1)
        let q = (p.0 - a.0, p.1 - a.1)
        let t = max(0, min(1, (q.0 * d.0 + q.1 * d.1) / (d.0 * d.0 + d.1 * d.1)))
        let dx = q.0 - d.0 * t
        let dy = q.1 - d.1 * t
        return sqrtf(dx * dx + dy * dy)
    }

    private static func mix(_ a: (Float, Float, Float), _ b: (Float, Float, Float), _ t: Float) -> (Float, Float, Float) {
        let k = max(0, min(1, t))
        return (a.0 + (b.0 - a.0) * k, a.1 + (b.1 - a.1) * k, a.2 + (b.2 - a.2) * k)
    }

    private static func sampleColor(_ x: Float, _ y: Float) -> (Float, Float, Float, Float) {
        let r: Float = 0.23
        let dx = max(0, abs(x - 0.5) - (0.5 - r))
        let dy = max(0, abs(y - 0.5) - (0.5 - r))
        if sqrtf(dx * dx + dy * dy) > r { return (0, 0, 0, 0) }
        var c = mix((0.22, 0.12, 0.09), (0.07, 0.045, 0.05), y)

        let cy: Float = 0.50
        let u: Float
        if y < cy {
            u = min(segment((x, y), (0.26, 0.23), (0.26, cy)), segment((x, y), (0.74, 0.23), (0.74, cy))) - 0.058
        } else {
            u = abs(sqrtf((x - 0.5) * (x - 0.5) + (y - cy) * (y - cy)) - 0.24) - 0.058
        }
        var teeth = Float.greatestFiniteMagnitude
        for i in 0..<7 {
            let rad = Float(i) * 30.0 * .pi / 180.0
            let s = sinf(rad)
            let k = cosf(rad)
            let d = segment((x, y), (0.5 + 0.28 * k, cy + 0.28 * s), (0.5 + 0.325 * k, cy + 0.325 * s)) - 0.03
            if d < teeth { teeth = d }
        }
        if min(u, teeth) < 0 {
            c = mix((1.0, 0.66, 0.36), (0.78, 0.27, 0.13), (y - 0.15) / 0.7)
        }

        let a: (Float, Float) = (0.435, 0.325)
        let b: (Float, Float) = (0.435, 0.575)
        let t: (Float, Float) = (0.645, 0.45)
        func side(_ p: (Float, Float), _ q: (Float, Float)) -> Float {
            (q.0 - p.0) * (y - p.1) - (q.1 - p.1) * (x - p.0)
        }
        let inside = side(a, t) > 0 && side(t, b) > 0 && side(b, a) > 0
        let edge = min(segment((x, y), a, b), min(segment((x, y), b, t), segment((x, y), t, a)))
        if inside || edge < 0.018 {
            c = (1.0, 0.95, 0.88)
        }
        return (c.0, c.1, c.2, 1.0)
    }

    static func renderRGBA(size: Int, samplesPerAxis: Int = 3) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size * size * 4)
        let n = samplesPerAxis
        let invN2 = 1.0 / Float(n * n)
        let invSize = 1.0 / Float(size)
        for py in 0..<size {
            for px in 0..<size {
                var sr: Float = 0, sg: Float = 0, sb: Float = 0, sa: Float = 0
                for ky in 0..<n {
                    let y = (Float(py) + (Float(ky) + 0.5) / Float(n)) * invSize
                    for kx in 0..<n {
                        let x = (Float(px) + (Float(kx) + 0.5) / Float(n)) * invSize
                        let c = sampleColor(x, y)
                        sr += c.0 * c.3
                        sg += c.1 * c.3
                        sb += c.2 * c.3
                        sa += c.3
                    }
                }
                let a = max(sa, 1e-6)
                let idx = (py * size + px) * 4
                out[idx]     = UInt8(max(0, min(255, (sr / a * 255).rounded())))
                out[idx + 1] = UInt8(max(0, min(255, (sg / a * 255).rounded())))
                out[idx + 2] = UInt8(max(0, min(255, (sb / a * 255).rounded())))
                out[idx + 3] = UInt8(max(0, min(255, (sa * invN2 * 255).rounded())))
            }
        }
        return out
    }

    static func makeImage(size: Int, paddedForMacIcon: Bool = false) -> NSImage {
        let px = size
        let inner = paddedForMacIcon ? (px * 824 / 1024) : px
        let rgba = renderRGBA(size: inner, samplesPerAxis: inner <= 128 ? 3 : 2)
        var finalBytes: [UInt8]
        if paddedForMacIcon {
            finalBytes = [UInt8](repeating: 0, count: px * px * 4)
            let off = (px - inner) / 2
            for y in 0..<inner {
                let srcStart = y * inner * 4
                let dstStart = ((y + off) * px + off) * 4
                finalBytes.replaceSubrange(dstStart..<(dstStart + inner * 4), with: rgba[srcStart..<(srcStart + inner * 4)])
            }
        } else {
            finalBytes = rgba
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let data = Data(finalBytes)
        let provider = CGDataProvider(data: data as CFData)!
        let cg = CGImage(
            width: px, height: px, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: px * 4, space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )!
        return NSImage(cgImage: cg, size: NSSize(width: px, height: px))
    }

    static func writeICNS(to url: URL) throws {
        let entries: [(String, Int)] = [
            ("ic11", 32), ("ic12", 64), ("ic07", 128), ("ic13", 256), ("ic14", 512), ("ic10", 1024)
        ]
        var body = Data()
        for (tag, sz) in entries {
            let img = makeImage(size: sz, paddedForMacIcon: true)
            guard let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { continue }
            body.append(contentsOf: tag.utf8)
            var len = UInt32(png.count + 8).bigEndian
            body.append(Data(bytes: &len, count: 4))
            body.append(png)
        }
        var out = Data("icns".utf8)
        var total = UInt32(body.count + 8).bigEndian
        out.append(Data(bytes: &total, count: 4))
        out.append(body)
        try out.write(to: url)
    }
}
