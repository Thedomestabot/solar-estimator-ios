import Foundation

public struct Bar: Sendable {
    public var x0: Int, x1: Int, top: Int
    public var edge = 0.0, x = 0.0, y = 0.0, slot = 0
    public var label = "", printed: Double?
    var center: Double { Double(x0 + x1) / 2 }
}

public struct Chart: Sendable {
    public var score: Double, base: Int, bars: [Bar], pitch: Double, maxH: Int, barWidth: Int, threshold: Float
    public var y0 = 0.0, ticks: [Double] = [], axisX: Int?, slope = 0.0
    var left: Int { bars[0].x0 }
    var right: Int { bars[bars.count - 1].x1 }
    var topY: Double { bars.map(\.y).min() ?? 0 }
}

/// Finds rows of bars standing on a shared baseline. Same method as reader.js on the website.
enum ChartDetector {
    private static let none = 1_000_000

    static func detect(_ img: PixelImage) -> [Chart] {
        let ink = InkMap(img)
        let all = [Float(30), 60, 110].flatMap { candidates(ink, $0).prefix(6) }.sorted { $0.score > $1.score }
        var out: [Chart] = []
        for c in all {
            if out.count >= 4 || c.score < (out.first.map { $0.score * 0.5 } ?? 60) { break }
            if out.contains(where: { abs($0.base - c.base) < 12 && $0.left < c.right && c.left < $0.right }) { continue }
            out.append(refine(ink, c))
        }
        return out
    }

    static func quality(_ img: PixelImage) -> Double {
        let ink = InkMap(img)
        return [Float(30), 60].map { candidates(ink, $0).first?.score ?? 0 }.max() ?? 0
    }

    private static func splitSteps(_ tops: [Int], _ a: Int, _ b: Int) -> [(Int, Int)] {
        var out: [(Int, Int)] = [], s = a
        for x in (a + 1)...(b + 1) {
            let m = median(Array(tops[max(s, x - 6)..<x]))
            let jump = x > b || (abs(tops[x] - m) > 2 && abs(tops[min(b, x + 2)] - m) > 2)
            if jump { if x - s >= 3 { out.append((s, x - 1)) }; s = x }
        }
        return out
    }

    static func candidates(_ ink: InkMap, _ thr: Float) -> [Chart] {
        let W = ink.width, H = ink.height
        guard W > 20, H > 30 else { return [] }
        var ends = [[(x: Int, s: Int)]](repeating: [], count: H), weight = [Int](repeating: 0, count: H + 4)
        ink.d.withUnsafeBufferPointer { d in
            for x in 0..<W {
                var s = -1
                for y in 0...H {
                    let on = y < H && d[y * W + x] > thr
                    if on && s < 0 { s = y } else if !on && s >= 0 {
                        ends[y - 1].append((x, s))
                        if y - s >= 6 { weight[y - 1] += min(60, y - s) }
                        s = -1
                    }
                }
            }
        }
        let d = ink.d
        let rows = (12..<(H - 1)).map { (w: weight[$0 - 1] + weight[$0] + weight[$0 + 1], y: $0) }.filter { $0.w > 250 }.sorted { $0.w > $1.w }
        var used: [Int] = [], res: [Chart] = []
        for (_, y) in rows {
            if used.count > 45 { break }
            if used.contains(where: { abs($0 - y) < 5 }) { continue }
            used.append(y)
            var top = [Int](repeating: none, count: W)
            for k in max(0, y - 3)...min(H - 1, y + 3) { for e in ends[k] { top[e.x] = min(top[e.x], e.s) } }
            let thin = top.filter { $0 < none && y - $0 < 7 }.map { y - $0 + 1 }
            let limit = y - ((thin.count > 8 ? median(thin) : 0) + 2)
            func ok(_ x: Int) -> Bool { top[x] < none && top[x] <= limit }
            func inked(_ x: Int) -> Bool { d[(y - 4) * W + x] > thr && d[(y - 2) * W + x] > thr }
            for x in 1..<(W - 1) where !ok(x) && ok(x - 1) && inked(x) {      // x-axis tick under the bar
                var e = x
                while e < W - 1 && e - x < 10 && !ok(e) && inked(e) { e += 1 }
                if ok(e) && abs(top[e] - top[x - 1]) < 3 { for q in x..<e { top[q] = top[x - 1] } }
            }
            var segs: [(Int, Int)] = [], s = -1
            for x in 0...W {
                let o = x < W && ok(x)
                if o && s < 0 { s = x }
                if !o && s >= 0 { if x - s >= 4 { segs.append((s, x - 1)) }; s = -1 }
            }
            if segs.isEmpty { continue }
            func width(_ g: (Int, Int)) -> Int { g.1 - g.0 + 1 }
            var mw = median(segs.map(width))
            if segs.count < 4 {
                segs = segs.flatMap { splitSteps(top, $0.0, $0.1) }
                if segs.isEmpty { continue }
                mw = median(segs.map(width))
            } else {
                segs = segs.flatMap { Double(width($0)) > Double(mw) * 1.6 ? splitSteps(top, $0.0, $0.1) : [$0] }
            }
            segs = segs.flatMap { g -> [(Int, Int)] in
                let w = Double(width(g)), k = Int((w / Double(mw)).rounded())
                if k < 2 || w < 1.7 * Double(mw) { return [g] }
                return (0..<k).map { i in (g.0 + Int((Double(i) * w / Double(k)).rounded()), g.0 + Int((Double(i + 1) * w / Double(k)).rounded()) - 1) }
            }
            var bars: [Bar] = segs.compactMap { g in
                let w = Double(width(g))
                guard w >= 5, w > Double(mw) * 0.62, w < Double(mw) * 1.5 else { return nil }
                let t = top[g.0...g.1].filter { $0 < none }.sorted()
                guard !t.isEmpty else { return nil }
                let need = Double(t.count) * 0.2
                let pick = t.first { v in Double(t.reduce(0) { $0 + ($1 >= v && $1 <= v + 2 ? 1 : 0) }) >= need } ?? t[t.count - 1]
                return Bar(x0: g.0, x1: g.1, top: pick)
            }
            if bars.count < 3 { continue }
            var gaps = zip(bars.dropFirst(), bars).map { $0.center - $1.center }
            let pitch = median(gaps)
            guard pitch > 0 else { continue }
            var best: [Bar] = [], cur = [bars[0]]
            for i in 1..<bars.count {
                if gaps[i - 1] > pitch * 4.5 { if cur.count > best.count { best = cur }; cur = [] }
                cur.append(bars[i])
            }
            if cur.count > best.count { best = cur }
            bars = best
            if bars.count < 3 || bars.count > 40 { continue }
            gaps = zip(bars.dropFirst(), bars).map { $0.center - $1.center }
            let even = gaps.filter { let r = $0 / pitch; return r > 0.8 && abs(r - r.rounded()) < 0.16 }.count
            let reg = Double(even) / Double(gaps.count)
            let hs = bars.map { y - $0.top + 1 }, maxH = hs.max()!, minH = hs.min()!
            if maxH < 15 || Double(maxH) < Double(mw) * 0.8 { continue }
            let area = zip(bars, hs).reduce(0) { $0 + $1.1 * ($1.0.x1 - $1.0.x0 + 1) }
            let levels = Set(hs.map { Int((Double($0) / max(2, Double(maxH) * 0.02)).rounded()) }).count
            let flat = Double(maxH - minH) < max(3, Double(maxH) * 0.04) ? 0.12 : 1
            let score = Double(min(bars.count, 14)) * (0.15 + reg * reg) * log2(Double(area)) * flat * min(1, 0.3 + Double(levels) / Double(bars.count))
            res.append(Chart(score: score, base: y, bars: bars, pitch: pitch, maxH: maxH, barWidth: mw, threshold: thr))
        }
        return res.sorted { $0.score > $1.score }
    }

    /// Sub-pixel bar tops, baseline and tick marks.
    static func refine(_ ink: InkMap, _ chart: Chart) -> Chart {
        var c = chart
        let d = ink.d, W = ink.width, H = ink.height, L = c.left, R = c.right, base = c.base
        func prof(_ a: Int, _ b: Int, _ y: Int) -> Double {
            guard y >= 0, y < H, a >= 0, b < W, a <= b else { return 0 }
            var s: Float = 0
            for x in a...b { s += d[y * W + x] }
            return Double(s) / Double(b - a + 1)
        }
        func centroid(_ cols: [Int], _ a: Int, _ b: Int) -> (y: Double, peak: Double) {
            var s = 0.0, m = 0.0, pk = 0.0
            guard !cols.isEmpty, max(0, a) <= min(H - 1, b) else { return (0, 0) }
            for y in max(0, a)...min(H - 1, b) {
                var v = cols.reduce(0.0) { $0 + Double(d[y * W + $1]) } / Double(cols.count)
                if v < 8 { v = 0 }
                pk = max(pk, v); s += v * (Double(y) + 0.5); m += v
            }
            return (m > 0 ? s / m : 0, pk)
        }
        var gapCols: [Int] = []
        for i in 1..<c.bars.count { gapCols += Array(stride(from: c.bars[i - 1].x1 + 3, to: c.bars[i].x0 - 2, by: 1)) }
        gapCols += Array(stride(from: max(0, L - 12), to: L - 3, by: 1)) + Array(stride(from: R + 4, to: min(W, R + 13), by: 1))

        // Lean of the baseline, from the bottom edge of each bar
        var pts: [(Double, Double)] = []
        for b in c.bars where base - b.top >= 9 {
            var y = base - 5, v = prof(b.x0 + 2, b.x1 - 2, y)
            let half = max(v, prof(b.x0 + 2, b.x1 - 2, base - 1)) / 2
            while y < base + 8 && v > half {
                y += 1
                let n = prof(b.x0 + 2, b.x1 - 2, y)
                if n <= half { pts.append((b.center, Double(y - 1) + (v - half) / (v - n))); break }
                v = n
            }
        }
        if pts.count >= 4 {
            var sl: [Double] = []
            for i in pts.indices { for j in pts.indices where pts[j].0 - pts[i].0 > Double(R - L) * 0.3 { sl.append((pts[j].1 - pts[i].1) / (pts[j].0 - pts[i].0)) } }
            c.slope = median(sl.map { $0 })
        }

        var stroke: [Double] = []
        for i in c.bars.indices {
            let b = c.bars[i], w = Double(b.x1 - b.x0 + 1)
            let a = Int((Double(b.x0) + w * 0.22).rounded()), z = Int((Double(b.x1) - w * 0.22).rounded())
            let p = (b.top - 4..<b.top + 12).map { prof(a, z, $0) }
            let pk = max(1, p[3..<9].max()!)
            let r = p.firstIndex { $0 >= pk * 0.88 } ?? 4
            let before = p[max(0, r - 3)..<r].reduce(0) { $0 + ($1 > pk * 0.05 ? $1 : 0) } / pk
            c.bars[i].edge = Double(b.top - 4 + r) - before
            if base - b.top > 14 {
                let q = median(Array(p.suffix(4)))
                if q < pk * 0.85 {
                    var t = before
                    for k in r..<min(r + 8, p.count) { let f = (p[k] - q) / (pk - q); if f < 0.08 { break }; t += min(1, f) }
                    stroke.append(t)
                } else { stroke.append(0) }
            }
        }
        let st = stroke.filter { $0 > 0.5 && $0 < 8 }
        let half = !st.isEmpty && Double(st.count) >= Double(stroke.count) * 0.4 ? median(st) / 2 : 0
        let ax = centroid(gapCols, base - 5, base + 3)
        if ax.peak > 25 { c.y0 = ax.y } else {
            let b = c.bars.min { $0.top < $1.top }!, pk = max(1, prof(b.x0 + 2, b.x1 - 2, base - 3))
            let s = (base - 2...base + 2).reduce(0.0) { $0 + min(1, prof(b.x0 + 2, b.x1 - 2, $1) / pk) }
            c.y0 = Double(base - 2) + s - half
        }
        let firstX = Double(L + c.bars[0].x1 + 1) / 2
        for i in c.bars.indices {
            c.bars[i].y = c.bars[i].edge + half
            c.bars[i].x = Double(c.bars[i].x0 + c.bars[i].x1 + 1) / 2
            c.bars[i].slot = Int(((c.bars[i].x - firstX) / c.pitch).rounded())
        }

        // Axis line and tick marks beside the plot, else gridlines
        let tall = c.bars.map(\.top).min()!, from = max(0, tall - c.maxH * 6 / 10)
        var ticks: [Double] = []
        for side in [-1, 1] {
            let start = side < 0 ? L - 3 : R + 3
            for k in 0..<(Int(c.pitch * 3) + 30) {
                let x = start + side * k
                if x < 6 || x >= W - 6 || tall + 2 >= base - 3 { break }
                let m = Double(base - 3 - (tall + 2))
                func cover(_ x: Int) -> Double { Double((tall + 2..<base - 3).reduce(0) { $0 + (d[$1 * W + x] > c.threshold ? 1 : 0) }) / m }
                if cover(x) < 0.85 { continue }
                var e = x
                while e > 6 && e < W - 6 && cover(e + side) >= 0.5 { e += side }
                if abs(e - x) > 8 { break }
                c.axisX = e
                for dir in [side, -side] {
                    let tx = dir == side ? [e + side * 2, e + side * 3] : [x - side * 2, x - side * 3]
                    var got: [Double] = [], s = -1
                    for y in from..<max(from, base - 4) {
                        let v = (d[y * W + tx[0]] + d[y * W + tx[1]]) / 2 > 22
                        if v && s < 0 { s = y }
                        if !v && s >= 0 { if y - s <= 6 { got.append(centroid(tx, s - 1, y).y) }; s = -1 }
                    }
                    if got.count > ticks.count && got.count < 25 { ticks = got }
                }
                break
            }
            if !ticks.isEmpty { break }
        }
        if ticks.isEmpty && gapCols.count > 6 {
            var s = -1
            for y in from..<max(from, base - 5) {
                let v = Double(gapCols.reduce(0) { $0 + (d[y * W + $1] > 9 ? 1 : 0) }) > Double(gapCols.count) * 0.8
                if v && s < 0 { s = y }
                if !v && s >= 0 { if y - s <= 5 { ticks.append(centroid(gapCols, s - 1, y).y) }; s = -1 }
            }
        }
        // Keep only marks on an even grid measured from the baseline
        if !ticks.isEmpty {
            var best: [Double] = [], bestScore = -9.0
            for t in ticks {
                for n in 1...10 {
                    let g = (c.y0 - t) / Double(n)
                    if g < 8 { break }
                    let ok = ticks.filter { let r = (c.y0 - $0) / g; return r.rounded() > 0 && abs(r - r.rounded()) * g < max(1.3, g * 0.03) }
                    guard let far = ok.map({ ((c.y0 - $0) / g).rounded() }).max() else { continue }
                    let sc = Double(ok.count) - 0.35 * (far - Double(ok.count))
                    if sc > bestScore { best = ok; bestScore = sc }
                }
            }
            ticks = best.count == 1 && ticks.count > 1 ? [] : best
        }
        c.ticks = ticks.sorted(by: >)
        return c
    }
}
