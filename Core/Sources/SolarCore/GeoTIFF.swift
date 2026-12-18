import Foundation
#if canImport(ImageIO)
import ImageIO
import CoreGraphics
#endif

/// One band of a GeoTIFF from Google's Solar API: the roof mask or the height map.
public struct GeoGrid: Sendable {
    public var width: Int, height: Int
    public var values: [Float]
    /// Top-left corner and pixel size, in the file's map units.
    public var originX: Double, originY: Double, pixelX: Double, pixelY: Double
    /// EPSG code: 326zz / 327zz for UTM, 4326 for plain latitude and longitude.
    public var epsg: Int
    /// What the file was, for trouble reports.
    public var about: String = ""

    public subscript(row: Int, col: Int) -> Float { values[row * width + col] }

    /// Latitude and longitude of a point given in pixels (0,0 is the top-left corner of the first pixel).
    public func latLng(col: Double, row: Double) -> (Double, Double) {
        let x = originX + col * pixelX, y = originY - row * pixelY
        if epsg == 4326 || epsg == 0 { return (y, x) }
        let zone = epsg % 100, north = epsg / 100 == 326
        return UTM.toLatLng(easting: x, northing: y, zone: zone, north: north)
    }
}

public enum GeoTIFFError: Error { case notTIFF, unsupported(String), damaged }

public enum GeoTIFF {
    public static func read(_ data: Data) throws -> GeoGrid {
        let b = [UInt8](data)
        guard b.count > 8 else { throw GeoTIFFError.notTIFF }
        let little: Bool
        if b[0] == 0x49 && b[1] == 0x49 { little = true } else if b[0] == 0x4D && b[1] == 0x4D { little = false } else { throw GeoTIFFError.notTIFF }
        func u16(_ o: Int) -> Int {
            guard o + 1 < b.count else { return 0 }
            return little ? Int(b[o]) | Int(b[o + 1]) << 8 : Int(b[o]) << 8 | Int(b[o + 1])
        }
        func u32(_ o: Int) -> Int {
            guard o + 3 < b.count else { return 0 }
            let v0 = Int(b[o]), v1 = Int(b[o + 1]), v2 = Int(b[o + 2]), v3 = Int(b[o + 3])
            return little ? v0 | v1 << 8 | v2 << 16 | v3 << 24 : v0 << 24 | v1 << 16 | v2 << 8 | v3
        }
        func u64(_ o: Int) -> UInt64 {
            var v: UInt64 = 0
            for i in 0..<8 { let byte = UInt64(b[o + (little ? 7 - i : i)]); v = v << 8 | byte }
            return v
        }
        let big = u16(2) == 43
        guard big || u16(2) == 42 else { throw GeoTIFFError.notTIFF }
        let ifd = big ? Int(u64(8)) : u32(4)
        guard ifd > 0, ifd < b.count else { throw GeoTIFFError.damaged }
        var tags: [Int: [Double]] = [:]
        let count = big ? Int(u64(ifd)) : u16(ifd)
        let entry = big ? 20 : 12, first = ifd + (big ? 8 : 2), inline = big ? 8 : 4
        for e in 0..<count {
            let at = first + e * entry
            let tag = u16(at), type = u16(at + 2), n = big ? Int(u64(at + 4)) : u32(at + 4)
            let size: Int = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 16: 8, 17: 8, 18: 8][type] ?? 1
            let valueAt = at + (big ? 12 : 8)
            let start = n * size <= inline ? valueAt : (big ? Int(u64(valueAt)) : u32(valueAt))
            guard n < 10_000_000, start + n * size <= b.count else { throw GeoTIFFError.damaged }
            var out: [Double] = []
            out.reserveCapacity(n)
            for i in 0..<n {
                let o = start + i * size
                switch type {
                case 3, 8: out.append(Double(u16(o)))
                case 4, 9, 13: out.append(Double(u32(o)))
                case 5: out.append(Double(u32(o)) / Double(max(1, u32(o + 4))))
                case 11: out.append(Double(Float(bitPattern: UInt32(u32(o)))))
                case 12: out.append(Double(bitPattern: u64(o)))
                case 16, 17, 18: out.append(Double(u64(o)))
                default: out.append(Double(b[o]))
                }
            }
            tags[tag] = out
        }
        func tag(_ t: Int, _ d: Double = 0) -> Int { Int(tags[t]?.first ?? d) }
        let width = tag(256), height = tag(257), bits = tag(258, 8), compression = tag(259, 1)
        let spp = tag(277, 1), predictor = tag(317, 1), format = tag(339, 1)
        guard width > 0, height > 0 else { throw GeoTIFFError.damaged }
        guard tag(284, 1) == 1 || spp == 1 else { throw GeoTIFFError.unsupported("planar") }
        let bytes = bits / 8
        let geo = place(tags)
        let about = "\(width)×\(height), \(bits) bit, format \(format), compression \(compression), predictor \(predictor), \(tags[322] != nil ? "tiles" : "strips"), EPSG \(geo.epsg)"
        do {
            guard bytes >= 1 else { throw GeoTIFFError.unsupported("\(bits) bit") }
            let values = try pixels(b, tags: tags, little: little, width: width, height: height, bits: bits, compression: compression, spp: spp, predictor: predictor, format: format)
            return GeoGrid(width: width, height: height, values: values, originX: geo.ox, originY: geo.oy, pixelX: geo.px, pixelY: geo.py, epsg: geo.epsg, about: about)
        } catch {
            if let values = systemPixels(data, width: width, height: height) {
                return GeoGrid(width: width, height: height, values: values, originX: geo.ox, originY: geo.oy, pixelX: geo.px, pixelY: geo.py, epsg: geo.epsg, about: about + ", system reader")
            }
            throw GeoTIFFError.unsupported(about)
        }
    }

    static func place(_ tags: [Int: [Double]]) -> (ox: Double, oy: Double, px: Double, py: Double, epsg: Int) {
        var epsg = 0
        if let keys = tags[34735], keys.count >= 4 {
            let n = Int(keys[3])
            for i in 0..<n where 4 + i * 4 + 3 < keys.count {
                let id = Int(keys[4 + i * 4]), value = Int(keys[4 + i * 4 + 3])
                if id == 3072 { epsg = value } else if id == 2048 && epsg == 0 { epsg = value }
            }
        }
        if let m = tags[34264], m.count >= 8 { return (m[3], m[7], m[0], -m[5], epsg) }   // ModelTransformation
        let scale = tags[33550] ?? [1, 1], tie = tags[33922] ?? [0, 0, 0, 0, 0, 0]
        let px = scale.first ?? 1, py = scale.count > 1 ? scale[1] : px
        let ox = (tie.count > 3 ? tie[3] : 0) - (tie.first ?? 0) * px
        let oy = (tie.count > 4 ? tie[4] : 0) + (tie.count > 1 ? tie[1] : 0) * py
        return (ox, oy, px, py, epsg)
    }

    static func systemPixels(_ data: Data, width: Int, height: Int) -> [Float]? {
        #if canImport(ImageIO)
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              img.width == width, img.height == height, let raw = img.dataProvider?.data as Data? else { return nil }
        let bytes = [UInt8](raw), bpc = img.bitsPerComponent, bpp = img.bitsPerPixel, row = img.bytesPerRow
        let float = img.bitmapInfo.contains(.floatComponents)
        let little = img.bitmapInfo.contains(.byteOrder32Little) || img.bitmapInfo.contains(.byteOrder16Little)
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let o = y * row + x * bpp / 8
                switch bpc {
                case 1: out[y * width + x] = Float((bytes[y * row + x / 8] >> (7 - UInt8(x % 8))) & 1)
                case 8: out[y * width + x] = Float(bytes[o])
                case 16:
                    let v = little ? UInt16(bytes[o]) | UInt16(bytes[o + 1]) << 8 : UInt16(bytes[o]) << 8 | UInt16(bytes[o + 1])
                    out[y * width + x] = Float(v)
                case 32:
                    var u: UInt32 = 0
                    for k in 0..<4 { u = u << 8 | UInt32(bytes[o + (little ? 3 - k : k)]) }
                    out[y * width + x] = float ? Float(bitPattern: u) : Float(u)
                default: return nil
                }
            }
        }
        return out
        #else
        return nil
        #endif
    }

    static func pixels(_ b: [UInt8], tags: [Int: [Double]], little: Bool, width: Int, height: Int, bits: Int, compression: Int, spp: Int, predictor: Int, format: Int) throws -> [Float] {
        func tag(_ t: Int, _ d: Double = 0) -> Int { Int(tags[t]?.first ?? d) }
        let bytes = bits / 8

        // Pieces: strips or tiles
        let tiled = tags[322] != nil
        let pw = tiled ? tag(322) : width
        let ph = tiled ? tag(323) : min(height, tag(278, Double(height)))
        let offsets = (tiled ? tags[324] : tags[273]) ?? [], lengths = (tiled ? tags[325] : tags[279]) ?? []
        guard offsets.count == lengths.count, !offsets.isEmpty else { throw GeoTIFFError.damaged }
        let across = tiled ? (width + pw - 1) / pw : 1
        let rowBytes = pw * spp * bytes
        var values = [Float](repeating: 0, count: width * height)

        if predictor == 3 {
            values = try readFloatPredictor(b, tags: tags, width: width, height: height, spp: spp, bytes: bytes, tiled: tiled, pw: pw, ph: ph, compression: compression)
        } else {
        for (p, off) in offsets.enumerated() {
            let o = Int(off), n = Int(lengths[p])
            guard o + n <= b.count else { throw GeoTIFFError.damaged }
            let raw = Array(b[o..<(o + n)])
            let px0 = tiled ? (p % across) * pw : 0
            let py0 = tiled ? (p / across) * ph : p * ph
            let rows = tiled ? ph : min(ph, height - py0)
            var piece: [UInt8]
            switch compression {
            case 1: piece = raw
            case 5: piece = LZW.decode(raw, limit: rows * rowBytes)
            case 8, 32946: piece = try Inflate.zlib(raw)
            default: throw GeoTIFFError.unsupported("compression \(compression)")
            }
            if piece.count < rows * rowBytes { piece += [UInt8](repeating: 0, count: rows * rowBytes - piece.count) }
            for r in 0..<rows {
                var line = Array(piece[(r * rowBytes)..<((r + 1) * rowBytes)])
                if predictor == 2 { undoHorizontal(&line, samples: pw * spp, bytes: bytes, little: little) }
                let y = py0 + r
                guard y < height else { continue }
                for c in 0..<pw {
                    let x = px0 + c
                    guard x < width else { break }
                    values[y * width + x] = sample(line, c * spp * bytes, bytes, format, little)
                }
            }
        }
        }

        return values
    }

    static func sample(_ line: [UInt8], _ at: Int, _ bytes: Int, _ format: Int, _ little: Bool) -> Float {
        var u: UInt64 = 0
        for k in 0..<bytes { u = u << 8 | UInt64(line[at + (little ? bytes - 1 - k : k)]) }
        switch (format, bytes) {
        case (3, 4): return Float(bitPattern: UInt32(truncatingIfNeeded: u))
        case (3, 8): return Float(Double(bitPattern: u))
        case (2, 1): return Float(Int8(truncatingIfNeeded: u))
        case (2, 2): return Float(Int16(truncatingIfNeeded: u))
        case (2, 4): return Float(Int32(truncatingIfNeeded: u))
        default: return Float(u)
        }
    }

    static func undoHorizontal(_ line: inout [UInt8], samples: Int, bytes: Int, little: Bool) {
        guard bytes == 1 || bytes == 2 || bytes == 4 else { return }
        func get(_ i: Int) -> UInt32 {
            var u: UInt32 = 0
            for k in 0..<bytes { u = u << 8 | UInt32(line[i * bytes + (little ? bytes - 1 - k : k)]) }
            return u
        }
        func put(_ i: Int, _ v: UInt32) {
            for k in 0..<bytes { line[i * bytes + (little ? k : bytes - 1 - k)] = UInt8(truncatingIfNeeded: v >> (8 * UInt32(k))) }
        }
        guard samples > 1 else { return }
        for i in 1..<samples { put(i, get(i) &+ get(i - 1)) }
    }

    /// Floating-point predictor (3): each row is differenced byte by byte, then split into byte planes.
    static func readFloatPredictor(_ b: [UInt8], tags: [Int: [Double]], width: Int, height: Int, spp: Int, bytes: Int, tiled: Bool, pw: Int, ph: Int, compression: Int) throws -> [Float] {
        let offsets = (tiled ? tags[324] : tags[273]) ?? [], lengths = (tiled ? tags[325] : tags[279]) ?? []
        let across = tiled ? (width + pw - 1) / pw : 1
        let rowBytes = pw * spp * bytes
        var values = [Float](repeating: 0, count: width * height)
        for (p, off) in offsets.enumerated() {
            let o = Int(off), n = Int(lengths[p])
            guard o + n <= b.count else { throw GeoTIFFError.damaged }
            let raw = Array(b[o..<(o + n)])
            let px0 = tiled ? (p % across) * pw : 0
            let py0 = tiled ? (p / across) * ph : p * ph
            let rows = tiled ? ph : min(ph, height - py0)
            var piece: [UInt8]
            switch compression {
            case 1: piece = raw
            case 5: piece = LZW.decode(raw, limit: rows * rowBytes)
            default: piece = try Inflate.zlib(raw)
            }
            if piece.count < rows * rowBytes { piece += [UInt8](repeating: 0, count: rows * rowBytes - piece.count) }
            for r in 0..<rows {
                var line = Array(piece[(r * rowBytes)..<((r + 1) * rowBytes)])
                for i in 1..<line.count { line[i] = line[i] &+ line[i - 1] }
                let y = py0 + r
                guard y < height else { continue }
                let count = pw * spp
                for c in 0..<pw {
                    let x = px0 + c
                    guard x < width else { break }
                    var u: UInt64 = 0
                    for k in 0..<bytes { u = u << 8 | UInt64(line[k * count + c * spp]) }
                    values[y * width + x] = bytes == 8 ? Float(Double(bitPattern: u)) : Float(bitPattern: UInt32(truncatingIfNeeded: u))
                }
            }
        }
        return values
    }
}

/// TIFF's LZW: codes read most significant bit first, 9 to 12 bits, widening one code early.
enum LZW {
    static func decode(_ input: [UInt8], limit: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(limit)
        var table: [[UInt8]] = (0..<256).map { [UInt8($0)] } + [[], []]
        var width = 9, bitPos = 0
        var prev: [UInt8]? = nil
        func next() -> Int? {
            guard bitPos + width <= input.count * 8 else { return nil }
            var v = 0
            for _ in 0..<width {
                let byte = Int(input[bitPos >> 3]), bit = (byte >> (7 - (bitPos & 7))) & 1
                v = v << 1 | bit; bitPos += 1
            }
            return v
        }
        while let code = next() {
            if code == 257 { break }
            if code == 256 {
                table = (0..<256).map { [UInt8($0)] } + [[], []]
                width = 9; prev = nil; continue
            }
            var entry: [UInt8]
            if code < table.count { entry = table[code] }
            else if let p = prev { entry = p + [p[0]] }
            else { break }
            out += entry
            if let p = prev { table.append(p + [entry[0]]) }
            prev = entry
            if table.count + 1 >= (1 << width) && width < 12 { width += 1 }
            if out.count >= limit { break }
        }
        return out
    }
}

/// zlib streams in TIFF deflate pieces.
enum Inflate {
    static func zlib(_ input: [UInt8]) throws -> [UInt8] {
        guard input.count > 2 else { throw GeoTIFFError.damaged }
        #if canImport(Darwin)
        let body = Data(input[2...])
        guard let out = try? (body as NSData).decompressed(using: .zlib) else { throw GeoTIFFError.damaged }
        return [UInt8](out as Data)
        #else
        throw GeoTIFFError.unsupported("deflate")
        #endif
    }
}

/// UTM grid coordinates to latitude and longitude (WGS 84).
public enum UTM {
    public static func toLatLng(easting: Double, northing: Double, zone: Int, north: Bool) -> (Double, Double) {
        let a = 6_378_137.0, f = 1 / 298.257223563, k0 = 0.9996
        let e2 = f * (2 - f), ep2 = e2 / (1 - e2)
        let x = easting - 500_000, y = north ? northing : northing - 10_000_000
        let m = y / k0
        let mu = m / (a * (1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256))
        let r = sqrt(1 - e2), e1 = (1 - r) / (1 + r)
        var phi = mu + (3 * e1 / 2 - 27 * pow(e1, 3) / 32) * sin(2 * mu)
        phi += (21 * e1 * e1 / 16 - 55 * pow(e1, 4) / 32) * sin(4 * mu)
        phi += (151 * pow(e1, 3) / 96) * sin(6 * mu) + (1097 * pow(e1, 4) / 512) * sin(8 * mu)
        let s = sin(phi), c = cos(phi), t = tan(phi)
        let c1 = ep2 * c * c, t1 = t * t, n1 = a / sqrt(1 - e2 * s * s)
        let r1 = a * (1 - e2) / pow(1 - e2 * s * s, 1.5), d = x / (n1 * k0)
        let d2 = d * d, d4 = d2 * d2, d6 = d4 * d2
        let latPart = d2 / 2 - (5 + 3 * t1 + 10 * c1 - 4 * c1 * c1 - 9 * ep2) * d4 / 24 + (61 + 90 * t1 + 298 * c1 + 45 * t1 * t1 - 252 * ep2 - 3 * c1 * c1) * d6 / 720
        let lat = phi - (n1 * t / r1) * latPart
        let lonPart = d - (1 + 2 * t1 + c1) * d2 * d / 6 + (5 - 2 * c1 + 28 * t1 - 3 * c1 * c1 + 8 * ep2 + 24 * t1 * t1) * d4 * d / 120
        let lon0 = Double(zone * 6 - 183)
        return (lat * 180 / .pi, lon0 + lonPart / c * 180 / .pi)
    }
}
