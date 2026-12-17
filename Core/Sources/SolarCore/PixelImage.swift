import CoreGraphics
import Foundation

/// RGBA pixels, top row first.
public struct PixelImage {
    public let width: Int, height: Int
    public var rgba: [UInt8]

    /// Draws on white, optionally scaled down, cropped (top-left origin) and turned clockwise.
    public init?(_ image: CGImage, crop: CGRect? = nil, scale: Double = 1, degrees: Double = 0) {
        let box = crop ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let w = max(1, Int((box.width * scale).rounded())), h = max(1, Int((box.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        if degrees != 0 {
            ctx.translateBy(x: Double(w) / 2, y: Double(h) / 2)
            ctx.rotate(by: -degrees * .pi / 180)
            ctx.translateBy(x: -Double(w) / 2, y: -Double(h) / 2)
        }
        let full = CGRect(x: -box.minX * scale, y: -(Double(image.height) - box.maxY) * scale,
                          width: Double(image.width) * scale, height: Double(image.height) * scale)
        ctx.draw(image, in: full)
        guard let data = ctx.data else { return nil }
        width = w; height = h
        rgba = Array(UnsafeRawBufferPointer(start: data, count: w * h * 4))
    }

    public var cgImage: CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

func median<T: Comparable & ExpressibleByIntegerLiteral>(_ a: [T]) -> T { a.isEmpty ? 0 : a.sorted()[a.count / 2] }

/// Distance of every pixel from the local paper colour. Handles shadows, tints and dark charts.
struct InkMap {
    let d: [Float], width: Int, height: Int

    init(_ img: PixelImage) {
        let W = img.width, H = img.height, n = W * H
        var out = [Float](repeating: 0, count: n)
        img.rgba.withUnsafeBufferPointer { p in
            var hist = [Int](repeating: 0, count: 256), total = 0
            for i in stride(from: 0, to: n, by: 7) {
                hist[(Int(p[i * 4]) * 3 + Int(p[i * 4 + 1]) * 6 + Int(p[i * 4 + 2])) / 10] += 1; total += 1
            }
            var acc = 0, mid = 0
            while mid < 255 { acc += hist[mid]; if acc * 2 >= total { break }; mid += 1 }
            let inv = mid < 100
            let bs = max(60, min(W, H) / 4), gw = max(1, Int((Double(W) / Double(bs)).rounded())), gh = max(1, Int((Double(H) / Double(bs)).rounded()))
            var bg = [[Float]](repeating: [Float](repeating: 0, count: gw * gh), count: 3)
            for c in 0..<3 {
                for gy in 0..<gh {
                    for gx in 0..<gw {
                        var h = [Int](repeating: 0, count: 256), k = 0
                        for y in stride(from: gy * H / gh, to: (gy + 1) * H / gh, by: 3) {
                            for x in stride(from: gx * W / gw, to: (gx + 1) * W / gw, by: 3) {
                                let v = Int(p[(y * W + x) * 4 + c]); h[inv ? 255 - v : v] += 1; k += 1
                            }
                        }
                        var a = 0, v = 255
                        while v > 0 { a += h[v]; if a * 5 >= k { break }; v -= 1 }
                        bg[c][gy * gw + gx] = Float(v)
                    }
                }
                let g = median(bg[c])
                for i in bg[c].indices where bg[c][i] < g * 0.6 { bg[c][i] = g }
            }
            for y in 0..<H {
                let fy = min(Float(gh - 1), max(0, (Float(y) + 0.5) * Float(gh) / Float(H) - 0.5))
                let y0 = Int(fy), y1 = min(gh - 1, y0 + 1), wy = fy - Float(y0)
                for x in 0..<W {
                    let fx = min(Float(gw - 1), max(0, (Float(x) + 0.5) * Float(gw) / Float(W) - 0.5))
                    let x0 = Int(fx), x1 = min(gw - 1, x0 + 1), wx = fx - Float(x0)
                    var m: Float = 0
                    let i = (y * W + x) * 4
                    for c in 0..<3 {
                        let v = Float(inv ? 255 - p[i + c] : p[i + c])
                        let top = bg[c][y0 * gw + x0] * (1 - wx) + bg[c][y0 * gw + x1] * wx
                        let low = bg[c][y1 * gw + x0] * (1 - wx) + bg[c][y1 * gw + x1] * wx
                        let t = top * (1 - wy) + low * wy
                        m = max(m, (t - v) * 255 / max(60, t))
                    }
                    out[y * W + x] = m
                }
            }
        }
        d = out; width = W; height = H
    }

    /// Black text on clean white paper, for the text reader.
    var flattened: PixelImage {
        var o = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            let v = UInt8(max(0, min(255, 255 - max(0, d[i] - 10) * 1.25)))
            o[i * 4] = v; o[i * 4 + 1] = v; o[i * 4 + 2] = v
        }
        return PixelImage(width: width, height: height, rgba: o)
    }
}

extension PixelImage { init(width: Int, height: Int, rgba: [UInt8]) { self.width = width; self.height = height; self.rgba = rgba } }
