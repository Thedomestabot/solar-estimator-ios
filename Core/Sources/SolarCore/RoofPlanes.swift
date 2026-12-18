import Foundation

extension RoofInsight {
    /// One roof plane, traced from Google's height map, with the panels that fit on it.
    public struct Plane: Codable, Equatable, Sendable {
        public var segment: Int, side: Int, sun: Double
        /// Outline as [latitude, longitude] points.
        public var outline: [[Double]]
        /// Each panel's four corners as [latitude, longitude].
        public var panels: [[[Double]]]
        public var pitch: Double? = nil, azimuth: Double? = nil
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
    public struct Found: Sendable { public var planes: [RoofInsight.Plane]; public var outline: [[Double]]; public var blocked: [Bool] = [] }

    /// Grid helpers on a w × h pixel image, index = row * w + col.
    struct Grid {
        let w: Int, h: Int
        func dilate(_ m: [Bool], _ n: Int) -> [Bool] { RoofInsight.grow(m, h, w, n, set: true) }
        func erode(_ m: [Bool], _ n: Int) -> [Bool] { RoofInsight.grow(m, h, w, n, set: false) }
        func open(_ m: [Bool], _ n: Int) -> [Bool] { dilate(erode(m, n), n) }
        func close(_ m: [Bool], _ n: Int) -> [Bool] { erode(dilate(m, n), n) }
        /// Pieces joined side by side; label 0 is empty.
        func label(_ m: [Bool]) -> (labels: [Int], sizes: [Int]) {
            var lab = [Int](repeating: 0, count: w * h), sizes = [0]
            for start in 0..<(w * h) where m[start] && lab[start] == 0 {
                let id = sizes.count
                var stack = [start], size = 0
                lab[start] = id
                while let p = stack.popLast() {
                    size += 1
                    let r = p / w, c = p % w
                    if r > 0, m[p - w], lab[p - w] == 0 { lab[p - w] = id; stack.append(p - w) }
                    if r < h - 1, m[p + w], lab[p + w] == 0 { lab[p + w] = id; stack.append(p + w) }
                    if c > 0, m[p - 1], lab[p - 1] == 0 { lab[p - 1] = id; stack.append(p - 1) }
                    if c < w - 1, m[p + 1], lab[p + 1] == 0 { lab[p + 1] = id; stack.append(p + 1) }
                }
                sizes.append(size)
            }
            return (lab, sizes)
        }
        /// Fills holes no bigger than `most` pixels (all holes when nil).
        func fillHoles(_ m: [Bool], most: Int? = nil) -> [Bool] {
            let (lab, sizes) = label(m.map { !$0 })
            var edge = Set<Int>()
            for c in 0..<w { edge.insert(lab[c]); edge.insert(lab[(h - 1) * w + c]) }
            for r in 0..<h { edge.insert(lab[r * w]); edge.insert(lab[r * w + w - 1]) }
            return m.indices.map { i in
                if m[i] { return true }
                let l = lab[i]
                if edge.contains(l) { return false }
                return most.map { sizes[l] <= $0 } ?? true
            }
        }
        /// Box average of `v` over `m` pixels, (2k+1) wide.
        func boxMean(_ v: [Double], _ m: [Bool], _ k: Int) -> [Double] {
            let ww = w + 1
            var s = [Double](repeating: 0, count: ww * (h + 1)), n = [Double](repeating: 0, count: ww * (h + 1))
            for r in 0..<h {
                for c in 0..<w {
                    let i = (r + 1) * ww + c + 1, on = m[r * w + c]
                    let x: Double = on ? v[r * w + c] : 0
                    s[i] = x + s[i - 1] + s[i - ww] - s[i - ww - 1]
                    n[i] = (on ? 1 : 0) + n[i - 1] + n[i - ww] - n[i - ww - 1]
                }
            }
            var out = [Double](repeating: .nan, count: w * h)
            for r in 0..<h {
                for c in 0..<w where m[r * w + c] {
                    let r0 = max(0, r - k), r1 = min(h, r + k + 1), c0 = max(0, c - k), c1 = min(w, c + k + 1)
                    let a = r1 * ww + c1, b = r0 * ww + c1, d = r1 * ww + c0, e = r0 * ww + c0
                    let cnt = n[a] - n[b] - n[d] + n[e]
                    if cnt > 0 { out[r * w + c] = (s[a] - s[b] - s[d] + s[e]) / cnt }
                }
            }
            return out
        }
    }

    /// Least-squares plane z = a·x + b·y + c through the given points.
    static func fit(_ xs: [Double], _ ys: [Double], _ zs: [Double]) -> (Double, Double, Double) {
        var sxx = 0.0, sxy = 0.0, syy = 0.0, sx = 0.0, sy = 0.0, sz = 0.0, sxz = 0.0, syz = 0.0
        let n = Double(xs.count)
        for i in xs.indices {
            let x = xs[i], y = ys[i], z = zs[i]
            sxx += x * x; sxy += x * y; syy += y * y; sx += x; sy += y; sz += z; sxz += x * z; syz += y * z
        }
        // Solve [[sxx sxy sx][sxy syy sy][sx sy n]] p = [sxz syz sz]
        let m = [[sxx, sxy, sx], [sxy, syy, sy], [sx, sy, n]], v = [sxz, syz, sz]
        func det3(_ a: [[Double]]) -> Double {
            let p1: Double = a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
            let p2: Double = a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
            let p3: Double = a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
            return p1 - p2 + p3
        }
        let d = det3(m)
        guard abs(d) > 1e-12 else { return (0, 0, n > 0 ? sz / n : 0) }
        var out = [0.0, 0.0, 0.0]
        for k in 0..<3 {
            var mk = m
            for r in 0..<3 { mk[r][k] = v[r] }
            out[k] = det3(mk) / d
        }
        return (out[0], out[1], out[2])
    }

    /// Finds the roof's outline and each roof plane from Google's height map, then lays panels on every plane
    /// 1 ft in from edges, ridges, hips and valleys, keeping clear of vents and other things sticking up.
    public static func find(dsm: GeoGrid, mask: GeoGrid, roof: RoofInsight) -> Found {
        let w = dsm.width, h = dsm.height, g = Grid(w: w, h: h)
        let lat0 = roof.latitude, lng0 = roof.longitude
        let east = cos(lat0 * .pi / 180) * 111_320, north = 110_574.0
        func local(_ ll: (Double, Double)) -> (Double, Double) { ((ll.1 - lng0) * east, (ll.0 - lat0) * north) }
        func latLng(_ p: (Double, Double)) -> [Double] { [lat0 + p.1 / north, lng0 + p.0 / east] }
        let o = local(dsm.latLng(col: 0, row: 0))
        let ec = local(dsm.latLng(col: Double(w), row: 0)), er = local(dsm.latLng(col: 0, row: Double(h)))
        let cx = ((ec.0 - o.0) / Double(w), (ec.1 - o.1) / Double(w)), cy = ((er.0 - o.0) / Double(h), (er.1 - o.1) / Double(h))
        func meters(_ c: Double, _ r: Double) -> (Double, Double) { (o.0 + c * cx.0 + r * cy.0, o.1 + c * cx.1 + r * cy.1) }
        let det = cx.0 * cy.1 - cx.1 * cy.0
        func pixel(_ p: (Double, Double)) -> (Double, Double) {
            let x = p.0 - o.0, y = p.1 - o.1
            return ((x * cy.1 - y * cy.0) / det, (cx.0 * y - cx.1 * x) / det)
        }
        let px = hypot(cx.0, cx.1)
        let none = Found(planes: [], outline: [])

        // 1. The house: Google's roof mask, cleaned, the piece under the house point, holes filled
        var raw = [Bool](repeating: false, count: w * h)
        var z = [Double](repeating: 0, count: w * h)
        for r in 0..<h {
            for c in 0..<w {
                let mr = min(mask.height - 1, r * mask.height / h), mc = min(mask.width - 1, c * mask.width / w)
                let v = dsm.values[r * w + c]
                z[r * w + c] = Double(v)
                raw[r * w + c] = mask.values[mr * mask.width + mc] > 0 && v.isFinite && v > -1000
            }
        }
        var foot = g.open(g.close(raw, 3), 2)
        let (lab0, sizes0) = g.label(foot)
        let home = pixel((0, 0))
        let hr = min(h - 1, max(0, Int(home.1))), hc = min(w - 1, max(0, Int(home.0)))
        var pick = lab0[hr * w + hc]
        if pick == 0 {
            var bestD = Double.infinity
            for i in 0..<(w * h) where lab0[i] > 0 && sizes0[lab0[i]] > 300 {
                let d = hypot(Double(i % w - hc), Double(i / w - hr))
                if d < bestD { bestD = d; pick = lab0[i] }
            }
        }
        guard pick > 0 else { return none }
        foot = g.fillHoles(lab0.map { $0 == pick })
        for i in 0..<(w * h) where foot[i] && !raw[i] { foot[i] = foot[i] && z[i].isFinite && z[i] > -1000 }

        // 2. Smoothed heights and the slope direction at every pixel
        let s = g.boxMean(z, foot, 3)
        let zz: [Double] = s.indices.map { s[$0].isFinite ? s[$0] : z[$0] }
        var nx = [Double](repeating: .nan, count: w * h), ny = nx, nz = nx
        for r in 2..<(h - 2) {
            for c in 2..<(w - 2) where foot[r * w + c] {
                let l = s[r * w + c - 2], rr = s[r * w + c + 2], u = s[(r - 2) * w + c], d = s[(r + 2) * w + c]
                guard l.isFinite, rr.isFinite, u.isFinite, d.isFinite else { continue }
                let dx: Double = (rr - l) / (4 * px), dy: Double = (u - d) / (4 * px)
                let len = sqrt(dx * dx + dy * dy + 1)
                nx[r * w + c] = -dx / len; ny[r * w + c] = -dy / len; nz[r * w + c] = 1 / len
            }
        }
        let ok = nx.map { $0.isFinite }
        let mx = g.boxMean(nx, ok, 2), my = g.boxMean(ny, ok, 2), mz = g.boxMean(nz, ok, 2)
        var dev = [Double](repeating: 99, count: w * h)
        for i in 0..<(w * h) where ok[i] {
            let len = sqrt(mx[i] * mx[i] + my[i] * my[i] + mz[i] * mz[i])
            guard len > 0 else { continue }
            let dot = (nx[i] * mx[i] + ny[i] * my[i] + nz[i] * mz[i]) / len
            dev[i] = acos(min(1, max(-1, dot))) * 180 / .pi
        }
        var xm = [Double](repeating: 0, count: w * h), ym = xm
        for r in 0..<h { for c in 0..<w { let p = meters(Double(c) + 0.5, Double(r) + 0.5); xm[r * w + c] = p.0; ym[r * w + c] = p.1 } }

        // 3. Grow flat regions from the smoothest spots
        var label = [Int](repeating: 0, count: w * h)
        var params: [Int: (Double, Double, Double)] = [:]
        let cosA: Double = cos(12 * Double.pi / 180), minPx = Int(2.0 / (px * px))
        var next = 1
        for seed in dev.indices.filter({ dev[$0] <= 4 }).sorted(by: { dev[$0] < dev[$1] }) where label[seed] == 0 {
            let id = next
            label[seed] = id
            var stack = [seed], members = [seed]
            var sx = nx[seed], sy = ny[seed], sz = nz[seed]
            var plane: (Double, Double, Double)? = nil
            while let p = stack.popLast() {
                let r = p / w, c = p % w
                var around: [Int] = []
                if r > 0 { around.append(p - w) }
                if r < h - 1 { around.append(p + w) }
                if c > 0 { around.append(p - 1) }
                if c < w - 1 { around.append(p + 1) }
                for q in around where label[q] == 0 && ok[q] {
                    let len = sqrt(sx * sx + sy * sy + sz * sz)
                    let dot = (nx[q] * sx + ny[q] * sy + nz[q] * sz) / len
                    if dot < cosA { continue }
                    if let pl = plane {
                        let fitZ: Double = pl.0 * xm[q] + pl.1 * ym[q] + pl.2
                        if abs(zz[q] - fitZ) > 0.2 { continue }
                    }
                    label[q] = id; stack.append(q); members.append(q)
                    sx += nx[q]; sy += ny[q]; sz += nz[q]
                    if [50, 200, 800, 3200, 12800].contains(members.count) {
                        plane = fit(members.map { xm[$0] }, members.map { ym[$0] }, members.map { zz[$0] })
                    }
                }
            }
            if members.count < minPx {
                for p in members { label[p] = -1 }
            } else {
                params[id] = fit(members.map { xm[$0] }, members.map { ym[$0] }, members.map { zz[$0] })
                next += 1
            }
        }
        for i in label.indices where label[i] < 0 { label[i] = 0 }
        guard !params.isEmpty else { return none }

        // 4. Join regions that are really the same plane
        func normal(_ p: (Double, Double, Double)) -> (Double, Double, Double) {
            let l = sqrt(p.0 * p.0 + p.1 * p.1 + 1); return (-p.0 / l, -p.1 / l, 1 / l)
        }
        var merged = true
        while merged {
            merged = false
            var pairs = Set<Int>()
            for r in 0..<h {
                for c in 0..<w {
                    let a = label[r * w + c]
                    guard a > 0 else { continue }
                    for (rr, cc) in [(r + 2, c), (r, c + 2)] where rr < h && cc < w {
                        let b = label[rr * w + cc]
                        if b > 0 && b != a { pairs.insert(min(a, b) * 100_000 + max(a, b)) }
                    }
                }
            }
            for key in pairs.sorted() {
                let a = key / 100_000, b = key % 100_000
                guard let pa = params[a], let pb = params[b] else { continue }
                let na = normal(pa), nb = normal(pb)
                guard na.0 * nb.0 + na.1 * nb.1 + na.2 * nb.2 > cos(10 * Double.pi / 180) else { continue }
                let both = label.indices.filter { label[$0] == a || label[$0] == b }
                var err = 0.0
                for i in both { err += abs(zz[i] - (pa.0 * xm[i] + pa.1 * ym[i] + pa.2)) }
                guard err / Double(max(1, both.count)) < 0.2 else { continue }
                for i in both { label[i] = a }
                params[a] = fit(both.map { xm[$0] }, both.map { ym[$0] }, both.map { zz[$0] })
                params[b] = nil
                merged = true
                break
            }
        }

        // 5. Every roof pixel goes to the nearby plane it fits best; pixels that fit none are obstacles
        var box: [Int: (Int, Int, Int, Int)] = [:]
        for i in label.indices where label[i] > 0 {
            let r = i / w, c = i % w, b = box[label[i]] ?? (r, r, c, c)
            box[label[i]] = (min(b.0, r), max(b.1, r), min(b.2, c), max(b.3, c))
        }
        var best = [Double](repeating: .infinity, count: w * h), owner = [Int](repeating: 0, count: w * h)
        let reach = Int((1.5 / px).rounded())
        for (id, p) in params {
            guard let b = box[id] else { continue }
            for r in max(0, b.0 - reach)...min(h - 1, b.1 + reach) {
                for c in max(0, b.2 - reach)...min(w - 1, b.3 + reach) where foot[r * w + c] {
                    let i = r * w + c
                    let e = abs(zz[i] - (p.0 * xm[i] + p.1 * ym[i] + p.2))
                    if e < best[i] { best[i] = e; owner[i] = id }
                }
            }
        }
        var obstacle = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where foot[i] {
            if best[i] > 0.2 { obstacle[i] = true; continue }
            if let p = params[owner[i]], abs(z[i] - (p.0 * xm[i] + p.1 * ym[i] + p.2)) > 0.25 { obstacle[i] = true }
        }
        // Only real objects count, not speckle: at least ~0.1 m²
        let (ob, obSizes) = g.label(obstacle)
        for i in 0..<(w * h) where obstacle[i] {
            if obSizes[ob[i]] < 10 { obstacle[i] = false } else { owner[i] = 0 }
        }

        // 6. Pieces: each plane can show up in more than one place
        var pieces: [(id: Int, plane: (Double, Double, Double), m: [Bool])] = []
        for (id, p) in params.sorted(by: { $0.key < $1.key }) {
            let m = g.open(owner.map { $0 == id }, 2)
            let (lab, sizes) = g.label(m)
            for k in 1..<sizes.count where sizes[k] >= minPx {
                pieces.append((id, p, g.fillHoles(lab.map { $0 == k }, most: Int(0.3 / (px * px)))))
            }
        }
        guard !pieces.isEmpty else { return none }

        // 7. Share out the whole roof between pieces (nearest piece), then straighten the edges between them
        var part = [Int](repeating: 0, count: w * h)
        var queue: [Int] = []
        for (k, piece) in pieces.enumerated() { for i in 0..<(w * h) where piece.m[i] { part[i] = k + 1; queue.append(i) } }
        var head = 0
        while head < queue.count {
            let p = queue[head]; head += 1
            let r = p / w, c = p % w
            var around: [Int] = []
            if r > 0 { around.append(p - w) }
            if r < h - 1 { around.append(p + w) }
            if c > 0 { around.append(p - 1) }
            if c < w - 1 { around.append(p + 1) }
            for q in around where foot[q] && part[q] == 0 { part[q] = part[p]; queue.append(q) }
        }
        for _ in 0..<3 {
            var bestVote = [Double](repeating: -1, count: w * h), winner = part
            for k in 1...pieces.count {
                let vote = g.boxMean(part.map { $0 == k ? 1.0 : 0.0 }, foot, 3)
                for i in 0..<(w * h) where foot[i] && vote[i] > bestVote[i] { bestVote[i] = vote[i]; winner[i] = k }
            }
            part = winner
        }

        // 8. Outlines with straight edges, lined up with the house
        let outer = simplify(trace(foot, w, h).map { meters($0.0, $0.1) }, 0.3)
        let axis = mainAxis(outer)
        let outline = regularize(outer, axis: axis, minLength: 0.35)
        let blocked = g.dilate(obstacle, 2)
        var planes: [RoofInsight.Plane] = []
        let segs = roof.segments ?? []
        for (k, piece) in pieces.enumerated() {
            let mine = largest(part.map { $0 == k + 1 }, w, h)
            guard mine.filter({ $0 }).count >= minPx else { continue }
            let poly = regularize(simplify(trace(mine, w, h).map { meters($0.0, $0.1) }, 0.4), axis: axis, minLength: 0.8)
            guard poly.count >= 3 else { continue }
            let p = piece.plane
            let pitch = atan(hypot(p.0, p.1)) * 180 / .pi
            let facing = (atan2(-p.0, -p.1) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            // Panels: inside the straightened outline, on the roof, clear of obstacles
            var spot = [Bool](repeating: false, count: w * h)
            for i in 0..<(w * h) where foot[i] && !blocked[i] && (part[i] == k + 1 || mine[i]) {
                spot[i] = inside((xm[i], ym[i]), poly)
            }
            func turn(_ a: Double, _ b: Double) -> Double { abs(((b - a + 540).truncatingRemainder(dividingBy: 360)) - 180) }
            // Panels run square to the house: its edges are measured counterclockwise from east, panel directions clockwise from north
            let bearing = -axis
            let angles: [Double] = pitch >= 5 ? [(-1...4).map { bearing + Double($0) * 90 }.min { turn($0, facing) < turn($1, facing) }!] : [bearing, bearing + 90]
            var panels: [[(Double, Double)]] = []
            for a in angles {
                let got = pack(spot, w, h, pitch: pitch, angle: a, meters: meters, pixel: pixel)
                if got.count > panels.count { panels = got }
            }
            // Sun: from Google's matching roof section, when there is one
            let center = (mine.indices.filter { mine[$0] }.map { xm[$0] }.reduce(0, +) / Double(max(1, mine.filter { $0 }.count)),
                          mine.indices.filter { mine[$0] }.map { ym[$0] }.reduce(0, +) / Double(max(1, mine.filter { $0 }.count)))
            var sun = 0.0, closest = Double.infinity
            for sg in segs where pitch < 6 || turn(sg.azimuth, facing) < 40 {
                let c = local((sg.centerLat, sg.centerLng)), d = hypot(c.0 - center.0, c.1 - center.1)
                if d < closest { closest = d; sun = sg.sunshine.count >= 6 ? sg.sunshine[5] : 0 }
            }
            planes.append(RoofInsight.Plane(segment: k, side: RoofInsight.side(azimuth: facing, pitch: pitch), sun: sun,
                                            outline: poly.map(latLng), panels: panels.map { $0.map(latLng) },
                                            pitch: pitch, azimuth: facing))
        }
        return Found(planes: planes, outline: outline.map(latLng), blocked: blocked)
    }

    static func inside(_ p: (Double, Double), _ poly: [(Double, Double)]) -> Bool {
        var yes = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.1 > p.1) != (b.1 > p.1) {
                let x: Double = (b.0 - a.0) * (p.1 - a.1) / (b.1 - a.1) + a.0
                if p.0 < x { yes.toggle() }
            }
            j = i
        }
        return yes
    }

    /// The house's main direction in degrees, from its outline's long edges.
    static func mainAxis(_ poly: [(Double, Double)]) -> Double {
        var s = 0.0, c = 0.0
        for i in poly.indices {
            let a = poly[i], b = poly[(i + 1) % poly.count]
            let len = hypot(b.0 - a.0, b.1 - a.1), t = atan2(b.1 - a.1, b.0 - a.0) * 4
            s += len * sin(t); c += len * cos(t)
        }
        return atan2(s, c) * 180 / .pi / 4
    }

    /// Snaps edges to the house's direction (every 45°) and rebuilds the corners where the edges meet.
    static func regularize(_ poly: [(Double, Double)], axis: Double, minLength: Double) -> [(Double, Double)] {
        var p = poly
        var changed = true
        while changed && p.count > 3 {
            changed = false
            for i in p.indices {
                let a = p[i], b = p[(i + 1) % p.count]
                if hypot(b.0 - a.0, b.1 - a.1) < minLength {
                    p[i] = ((a.0 + b.0) / 2, (a.1 + b.1) / 2)
                    p.remove(at: (i + 1) % p.count)
                    changed = true
                    break
                }
            }
        }
        guard p.count >= 3 else { return p }
        var lines: [(Double, Double, Double)] = []
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            var t = atan2(b.1 - a.1, b.0 - a.0) * 180 / .pi
            let snapped = axis + 45 * ((t - axis) / 45).rounded()
            if abs(t - snapped) < 12 { t = snapped }
            lines.append(((a.0 + b.0) / 2, (a.1 + b.1) / 2, t * .pi / 180))
        }
        var out: [(Double, Double)] = []
        for i in p.indices {
            let l1 = lines[(i + p.count - 1) % p.count], l2 = lines[i]
            let d1 = (cos(l1.2), sin(l1.2)), d2 = (cos(l2.2), sin(l2.2))
            let den = d1.0 * d2.1 - d1.1 * d2.0
            if abs(den) < 0.15 { out.append(p[i]); continue }
            let s: Double = ((l2.0 - l1.0) * d2.1 - (l2.1 - l1.1) * d2.0) / den
            let q = (l1.0 + s * d1.0, l1.1 + s * d1.1)
            out.append(hypot(q.0 - p[i].0, q.1 - p[i].1) > 1.0 ? p[i] : q)
        }
        return out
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
