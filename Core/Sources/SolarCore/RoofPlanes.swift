import Foundation

extension RoofInsight {
    /// One roof plane, traced from Google's height map, with the panels that fit on it.
    public struct Plane: Codable, Equatable, Sendable {
        public var segment: Int, side: Int, sun: Double
        /// Outline as [latitude, longitude] points.
        public var outline: [[Double]]
        /// Each panel's four corners as [latitude, longitude].
        public var panels: [[[Double]]]
        public var outlineCorners: [Corner] { outline.map { Corner(latitude: $0[0], longitude: $0[1]) } }
    }

    /// Planes in fill order: south, flat, east, west, north; sunniest first within each.
    public var orderedPlanes: [Plane] {
        (planes ?? []).sorted { $0.side != $1.side ? $0.side < $1.side : $0.sun > $1.sun }
    }

    /// Request for the height map and roof mask around the house.
    public func layersRequest(key: String) -> URLRequest {
        var reach = 15.0
        let east = cos(latitude * .pi / 180) * 111_320, north = 110_574.0
        for s in segments ?? [] {
            for (la, lo) in [(s.swLat, s.swLng), (s.neLat, s.neLng)] {
                reach = max(reach, hypot((lo - longitude) * east, (la - latitude) * north) + 4)
            }
        }
        var u = URLComponents(string: "https://solar.googleapis.com/v1/dataLayers:get")!
        u.queryItems = [.init(name: "location.latitude", value: String(latitude)), .init(name: "location.longitude", value: String(longitude)),
                        .init(name: "radiusMeters", value: String(Int(min(50, reach).rounded(.up)))), .init(name: "view", value: "IMAGERY_LAYERS"),
                        .init(name: "requiredQuality", value: "MEDIUM"), .init(name: "pixelSizeMeters", value: "0.1"), .init(name: "key", value: key)]
        var r = URLRequest(url: u.url!)
        r.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        return r
    }

    public struct Layers: Decodable { public var dsmUrl: String; public var maskUrl: String }

    public static func fileRequest(_ url: String, key: String) -> URLRequest? {
        guard var u = URLComponents(string: url) else { return nil }
        u.queryItems = (u.queryItems ?? []) + [.init(name: "key", value: key)]
        guard let full = u.url else { return nil }
        var r = URLRequest(url: full)
        r.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        return r
    }
}

/// Finds each roof plane from the height map, then packs panels on it 1 ft in from every edge, ridge, hip and valley.
public enum RoofPlanes {
    public static func find(dsm: GeoGrid, mask: GeoGrid, roof: RoofInsight) -> [RoofInsight.Plane] {
        guard let segments = roof.segments, !segments.isEmpty else { return [] }
        let w = dsm.width, h = dsm.height, px = dsm.pixelX
        let lat0 = roof.latitude, lng0 = roof.longitude
        let east = cos(lat0 * .pi / 180) * 111_320, north = 110_574.0
        func local(_ ll: (Double, Double)) -> (Double, Double) { ((ll.1 - lng0) * east, (ll.0 - lat0) * north) }
        func latLng(_ p: (Double, Double)) -> [Double] { [lat0 + p.1 / north, lng0 + p.0 / east] }

        // Pixels to meters around the house (straight lines are fine over 100 m)
        let o = local(dsm.latLng(col: 0, row: 0))
        let ec = local(dsm.latLng(col: Double(w), row: 0)), er = local(dsm.latLng(col: 0, row: Double(h)))
        let cx = ((ec.0 - o.0) / Double(w), (ec.1 - o.1) / Double(w)), cy = ((er.0 - o.0) / Double(h), (er.1 - o.1) / Double(h))
        func meters(_ c: Double, _ r: Double) -> (Double, Double) { (o.0 + c * cx.0 + r * cy.0, o.1 + c * cx.1 + r * cy.1) }
        let det = cx.0 * cy.1 - cx.1 * cy.0
        func pixel(_ p: (Double, Double)) -> (Double, Double) {
            let x = p.0 - o.0, y = p.1 - o.1
            return ((x * cy.1 - y * cy.0) / det, (cx.0 * y - cx.1 * x) / det)
        }

        // Roof pixels
        var roofPx = [Bool](repeating: false, count: w * h)
        for r in 0..<h {
            for c in 0..<w {
                let mr = min(mask.height - 1, r * mask.height / h), mc = min(mask.width - 1, c * mask.width / w)
                let z = dsm.values[r * w + c]
                roofPx[r * w + c] = mask.values[mr * mask.width + mc] > 0 && z.isFinite && z > -1000
            }
        }
        // Smooth heights over roof pixels only, 5 × 5
        var sum = [Double](repeating: 0, count: (w + 1) * (h + 1)), cnt = [Double](repeating: 0, count: (w + 1) * (h + 1))
        for r in 0..<h {
            for c in 0..<w {
                let i = (r + 1) * (w + 1) + c + 1, on = roofPx[r * w + c]
                let z: Double = on ? Double(dsm.values[r * w + c]) : 0
                sum[i] = z + sum[i - 1] + sum[i - (w + 1)] - sum[i - (w + 1) - 1]
                cnt[i] = (on ? 1 : 0) + cnt[i - 1] + cnt[i - (w + 1)] - cnt[i - (w + 1) - 1]
            }
        }
        var zs = [Double](repeating: .nan, count: w * h)
        for r in 0..<h {
            for c in 0..<w where roofPx[r * w + c] {
                let r0 = max(0, r - 2), r1 = min(h, r + 3), c0 = max(0, c - 2), c1 = min(w, c + 3)
                let a = r1 * (w + 1) + c1, b = r0 * (w + 1) + c1, d = r1 * (w + 1) + c0, e = r0 * (w + 1) + c0
                let n = cnt[a] - cnt[b] - cnt[d] + cnt[e]
                if n > 0 { zs[r * w + c] = (sum[a] - sum[b] - sum[d] + sum[e]) / n }
            }
        }
        // Slope and facing for every roof pixel, then the Google section it belongs to
        let boxes = segments.map { s -> (Double, Double, Double, Double) in
            let a = local((s.swLat, s.swLng)), b = local((s.neLat, s.neLng)); return (a.0 - 0.5, a.1 - 0.5, b.0 + 0.5, b.1 + 0.5)
        }
        var owner = [Int](repeating: -1, count: w * h)
        for r in 1..<(h - 1) {
            for c in 1..<(w - 1) where roofPx[r * w + c] {
                let zl = zs[r * w + c - 1], zr = zs[r * w + c + 1], zu = zs[(r - 1) * w + c], zd = zs[(r + 1) * w + c]
                guard zl.isFinite, zr.isFinite, zu.isFinite, zd.isFinite else { continue }
                let dx: Double = (zr - zl) / (2 * px), dy: Double = (zu - zd) / (2 * px)
                let slope = atan(hypot(dx, dy)) * 180 / .pi
                let facing = (atan2(-dx, -dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                let p = meters(Double(c) + 0.5, Double(r) + 0.5)
                var best = 1e9, who = -1
                for (i, s) in segments.enumerated() {
                    let bx = boxes[i]
                    guard p.0 >= bx.0, p.0 <= bx.2, p.1 >= bx.1, p.1 <= bx.3 else { continue }
                    var cost: Double
                    if s.pitch < 6 {
                        cost = slope < 8 ? slope : 1e9
                    } else {
                        let turn = abs(((facing - s.azimuth + 540).truncatingRemainder(dividingBy: 360)) - 180)
                        cost = slope >= 6 && turn < 35 ? turn + abs(slope - s.pitch) : 1e9
                    }
                    if cost < best { best = cost; who = i }
                }
                owner[r * w + c] = who
            }
        }

        // The house's main direction, from the planes' sizes
        var counts = [Int](repeating: 0, count: segments.count)
        for v in owner where v >= 0 { counts[v] += 1 }
        var sx = 0.0, sc = 0.0
        for (i, s) in segments.enumerated() where s.pitch >= 5 {
            let t = s.azimuth.truncatingRemainder(dividingBy: 90) * 4 * .pi / 180
            sx += Double(counts[i]) * sin(t); sc += Double(counts[i]) * cos(t)
        }
        let axis = ((atan2(sx, sc) * 180 / .pi / 4).truncatingRemainder(dividingBy: 90) + 90).truncatingRemainder(dividingBy: 90)
        func turn(_ a: Double, _ b: Double) -> Double { abs(((b - a + 540).truncatingRemainder(dividingBy: 360)) - 180) }
        func snap(_ az: Double) -> Double { (-1...4).map { axis + Double($0) * 90 }.min { turn($0, az) < turn($1, az) }! }

        var planes: [RoofInsight.Plane] = []
        for (i, s) in segments.enumerated() {
            var m = owner.map { $0 == i }
            guard m.contains(true) else { continue }
            m = RoofInsight.grow(m, h, w, 1, set: false); m = RoofInsight.grow(m, h, w, 1, set: true)
            m = RoofInsight.grow(m, h, w, 2, set: true); m = RoofInsight.grow(m, h, w, 2, set: false)
            m = largest(m, w, h)
            let area = Double(m.filter { $0 }.count) * px * px
            guard area >= 2 else { continue }
            let outline = trace(m, w, h).map { meters($0.0, $0.1) }
            let simple = simplify(outline, 0.3)
            guard simple.count >= 3 else { continue }
            let angles = s.pitch >= 5 ? [snap(s.azimuth)] : [axis, axis + 90]
            var best: [[(Double, Double)]] = []
            for a in angles {
                let got = pack(m, w, h, pitch: s.pitch, angle: a, meters: meters, pixel: pixel)
                if got.count > best.count { best = got }
            }
            planes.append(RoofInsight.Plane(segment: i, side: RoofInsight.side(azimuth: s.azimuth, pitch: s.pitch), sun: s.sunshine.count >= 6 ? s.sunshine[5] : 0,
                                            outline: simple.map(latLng), panels: best.map { $0.map(latLng) }))
        }
        return planes
    }

    /// Panels on one plane in straight rows, lined up with the house; rows centered and columns kept in line where that costs nothing.
    static func pack(_ m: [Bool], _ w: Int, _ h: Int, pitch: Double, angle: Double,
                     meters: (Double, Double) -> (Double, Double), pixel: ((Double, Double)) -> (Double, Double)) -> [[(Double, Double)]] {
        let k = cos(pitch * .pi / 180), t = angle * .pi / 180
        let r = (cos(t), -sin(t)), d = (sin(t), cos(t))
        var xs = 0.0, ys = 0.0, n = 0.0
        var pts: [(Double, Double)] = []
        for row in 0..<h { for col in 0..<w where m[row * w + col] { let p = meters(Double(col) + 0.5, Double(row) + 0.5); pts.append(p); xs += p.0; ys += p.1; n += 1 } }
        guard n > 0 else { return [] }
        let c = (xs / n, ys / n)
        func ground(_ u: Double, _ v: Double) -> (Double, Double) {
            let g: Double = v * k
            return (c.0 + u * r.0 + g * d.0, c.1 + u * r.1 + g * d.1)
        }
        var u0 = 1e9, u1 = -1e9, v0 = 1e9, v1 = -1e9
        for p in pts {
            let x = p.0 - c.0, y = p.1 - c.1
            let u: Double = x * r.0 + y * r.1, v: Double = (x * d.0 + y * d.1) / k
            u0 = min(u0, u); u1 = max(u1, u); v0 = min(v0, v); v1 = max(v1, v)
        }
        u0 -= 1; v0 -= 1; u1 += 1; v1 += 1
        let cell = 0.05, sb = RoofInsight.setback, gap = 0.02
        let nu = Int((u1 - u0) / cell) + 1, nv = Int((v1 - v0) / cell) + 1
        let wv = nv + 1
        var area = [Int](repeating: 0, count: (nu + 1) * wv)
        for iu in 0..<nu {
            for iv in 0..<nv {
                let g = ground(u0 + Double(iu) * cell, v0 + Double(iv) * cell)
                let q = pixel(g)
                let col = Int(q.0.rounded(.down)), row = Int(q.1.rounded(.down))
                let on = col >= 0 && row >= 0 && col < w && row < h && m[row * w + col]
                let here = on ? 1 : 0
                area[(iu + 1) * wv + iv + 1] = here + area[iu * wv + iv + 1] + area[(iu + 1) * wv + iv] - area[iu * wv + iv]
            }
        }
        func clear(_ u: Double, _ v: Double, _ a: Double, _ b: Double) -> Bool {
            let i0 = Int(((u - sb - u0) / cell).rounded()), i1 = Int(((u + a + sb - u0) / cell).rounded())
            let j0 = Int(((v - sb - v0) / cell).rounded()), j1 = Int(((v + b + sb - v0) / cell).rounded())
            guard i0 >= 0, j0 >= 0, i1 < nu, j1 < nv else { return false }
            let all = area[(i1 + 1) * wv + j1 + 1], top = area[i0 * wv + j1 + 1], side = area[(i1 + 1) * wv + j0], both = area[i0 * wv + j0]
            return Double(all - top - side + both) >= Double((i1 - i0 + 1) * (j1 - j0 + 1)) * 0.995
        }
        var best: [(Double, Double, Double, Double)] = [], bestAligned = -1
        for (a, b) in [(RoofInsight.panelLong, RoofInsight.panelShort), (RoofInsight.panelShort, RoofInsight.panelLong)] {
            let step = a + gap
            for ov in stride(from: 0.0, to: b + gap, by: 0.1) {
                // Most panels each row can hold, filling left to right
                var rows: [(v: Double, greedy: [Double])] = []
                var v = v0 + ov
                while v + b < v1 {
                    var g: [Double] = [], u = u0
                    while u + a < u1 { if clear(u, v, a, b) { g.append(u); u += step } else { u += cell } }
                    rows.append((v, g)); v += b + gap
                }
                guard rows.contains(where: { !$0.greedy.isEmpty }) else { continue }
                for ou in stride(from: 0.0, to: step, by: 0.1) {
                    var got: [(Double, Double, Double, Double)] = [], aligned = 0
                    for row in rows where !row.greedy.isEmpty {
                        let count = row.greedy.count
                        var starts: [Double] = [], s = u0 + ou
                        while s + Double(count) * step - gap < u1 {
                            if (0..<count).allSatisfy({ clear(s + Double($0) * step, row.v, a, b) }) { starts.append(s) }
                            s += step
                        }
                        if !starts.isEmpty {
                            let st = starts[starts.count / 2]
                            got += (0..<count).map { (st + Double($0) * step, row.v, a, b) }; aligned += 1
                        } else {
                            got += row.greedy.map { ($0, row.v, a, b) }
                        }
                    }
                    if got.count > best.count || (got.count == best.count && aligned > bestAligned) { best = got; bestAligned = aligned }
                }
            }
        }
        return best.sorted { abs($0.1 - $1.1) > 0.01 ? $0.1 < $1.1 : $0.0 < $1.0 }.map { u, v, a, b in
            [ground(u, v), ground(u + a, v), ground(u + a, v + b), ground(u, v + b)]
        }
    }

    static func largest(_ m: [Bool], _ w: Int, _ h: Int) -> [Bool] {
        var label = [Int](repeating: 0, count: w * h), sizes: [Int] = [0], next = 1
        for start in 0..<(w * h) where m[start] && label[start] == 0 {
            var stack = [start], size = 0
            label[start] = next
            while let p = stack.popLast() {
                size += 1
                let r = p / w, c = p % w
                for (rr, cc) in [(r - 1, c), (r + 1, c), (r, c - 1), (r, c + 1)] where rr >= 0 && cc >= 0 && rr < h && cc < w {
                    let q = rr * w + cc
                    if m[q] && label[q] == 0 { label[q] = next; stack.append(q) }
                }
            }
            sizes.append(size); next += 1
        }
        guard let top = sizes.indices.max(by: { sizes[$0] < sizes[$1] }), top > 0 else { return m }
        return label.map { $0 == top }
    }

    /// Outer edge of the filled pixels, as pixel-corner points (column, row).
    static func trace(_ m: [Bool], _ w: Int, _ h: Int) -> [(Double, Double)] {
        func on(_ r: Int, _ c: Int) -> Bool { r >= 0 && c >= 0 && r < h && c < w && m[r * w + c] }
        // Edges run clockwise around the filled area, keyed by their start corner
        var edges: [Int: [Int]] = [:]
        let cw = w + 1
        func key(_ x: Int, _ y: Int) -> Int { y * cw + x }
        for r in 0..<h {
            for c in 0..<w where m[r * w + c] {
                if !on(r - 1, c) { edges[key(c, r), default: []].append(key(c + 1, r)) }
                if !on(r, c + 1) { edges[key(c + 1, r), default: []].append(key(c + 1, r + 1)) }
                if !on(r + 1, c) { edges[key(c + 1, r + 1), default: []].append(key(c, r + 1)) }
                if !on(r, c - 1) { edges[key(c, r + 1), default: []].append(key(c, r)) }
            }
        }
        var longest: [Int] = []
        while let start = edges.keys.min() {
            var loop = [start], at = start
            while true {
                guard var outs = edges[at], let to = outs.last else { break }
                outs.removeLast()
                edges[at] = outs.isEmpty ? nil : outs
                if to == start { break }
                loop.append(to); at = to
            }
            if loop.count > longest.count { longest = loop }
        }
        return longest.map { (Double($0 % cw), Double($0 / cw)) }
    }

    /// Fewer points, same shape (Douglas–Peucker on a closed loop).
    static func simplify(_ p: [(Double, Double)], _ tol: Double) -> [(Double, Double)] {
        guard p.count > 3 else { return p }
        func dist(_ q: (Double, Double), _ a: (Double, Double), _ b: (Double, Double)) -> Double {
            let dx = b.0 - a.0, dy = b.1 - a.1, len = hypot(dx, dy)
            guard len > 0 else { return hypot(q.0 - a.0, q.1 - a.1) }
            return abs(dx * (a.1 - q.1) - dy * (a.0 - q.0)) / len
        }
        func dp(_ s: ArraySlice<(Double, Double)>) -> [(Double, Double)] {
            guard s.count > 2, let a = s.first, let b = s.last else { return Array(s) }
            var far = s.startIndex, most = 0.0
            for i in s.indices.dropFirst().dropLast() { let dd = dist(s[i], a, b); if dd > most { most = dd; far = i } }
            if most <= tol { return [a, b] }
            return Array(dp(s[s.startIndex...far]).dropLast()) + dp(s[far..<s.endIndex])
        }
        // Split the loop at the point farthest from the first one
        let first = p[0]
        let split = p.indices.max { hypot(p[$0].0 - first.0, p[$0].1 - first.1) < hypot(p[$1].0 - first.0, p[$1].1 - first.1) }!
        let back: [(Double, Double)] = Array(p[split...]) + [first]
        let one = dp(p[0...split]), two = dp(back[...])
        return Array(one.dropLast()) + Array(two.dropLast())
    }
}
