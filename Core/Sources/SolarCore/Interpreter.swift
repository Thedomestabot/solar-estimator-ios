import Foundation

public struct Word: Sendable {
    public var text: String, x0: Double, y0: Double, x1: Double, y1: Double
    public init(text: String, x0: Double, y0: Double, x1: Double, y1: Double) { self.text = text; self.x0 = x0; self.y0 = y0; self.x1 = x1; self.y1 = y1 }
    var cx: Double { (x0 + x1) / 2 }
    var cy: Double { (y0 + y1) / 2 }
    var h: Double { y1 - y0 }
    var number: Double? { Word.number(text) }

    static func number(_ s: String) -> Double? {
        var t = s.lowercased()
        for suffix in ["kwh", "k"] where t.hasSuffix(suffix) { t = String(t.dropLast(suffix.count)); break }
        t = String(t.filter { $0 != "$" && $0 != "," }).replacingOccurrences(of: "o", with: "0")
            .replacingOccurrences(of: "l", with: "1").replacingOccurrences(of: "i", with: "1").replacingOccurrences(of: "|", with: "1")
        guard t.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Double(t)
    }
}

/// Maps pixel height to value.
public struct Axis: Codable, Equatable, Sendable {
    public var y0: Double, y1: Double, v0 = 0.0, v1: Double?
    /// The top number marks the graph's ceiling (no bar reaches past it), as on utility bills.
    public var capped = false
    public func value(at y: Double) -> Double? { v1.map { max(0, v0 + (y0 - y) / (y0 - y1) * ($0 - v0)) } }
}

struct Interpretation { var chart: Chart, axis: Axis, unit: UsageUnit, checks: Int, fromPrinted: Bool, conflict: Bool, newestFirst: Bool }

enum Interpreter {
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func firstNumber(after pattern: String, in text: String) -> Double? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) else { return nil }
        return Double(text[r].replacingOccurrences(of: ",", with: ""))
    }
    static func matches(_ s: String, _ p: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }

    static func run(_ chart: Chart, _ words: [Word]) -> Interpretation {
        var c = chart
        let n = c.bars.count, y0 = c.y0, topY = c.topY, L = Double(c.left), R = Double(c.right), maxH = Double(c.maxH)
        let text = words.map(\.text).joined(separator: " ")

        // Numbers beside the axis
        func onAxis(_ w: Word) -> Bool { w.number != nil && w.cy > topY - maxH * 0.6 && w.cy < y0 + 14 }
        let leftEdge = c.axisX.map { Double($0) < L ? Double($0) + 2 : L } ?? L
        let leftWords = words.filter { onAxis($0) && $0.x1 < leftEdge }.sorted { $0.x1 > $1.x1 }
        let rightWords = words.filter { onAxis($0) && $0.x0 > R }.sorted { $0.x0 < $1.x0 }
        func column(_ a: [Word], _ key: (Word) -> Double) -> [Word] { a.first.map { f in a.filter { abs(key($0) - key(f)) < max(14, f.h * 1.6) } } ?? [] }
        var labels = column(leftWords, \.x1)
        let other = column(rightWords, \.x0)
        if labels.count < 2 && other.count > labels.count { labels = other }

        var pairs: [(y: Double, v: Double)] = []
        if !c.ticks.isEmpty {
            let marks = [y0] + c.ticks
            let gap = median(zip(marks.dropFirst(), marks).map { abs($0 - $1) })
            for t in marks {
                if let l = labels.min(by: { abs($0.cy - t) < abs($1.cy - t) }), abs(l.cy - t) < gap * 0.45 { pairs.append((t, l.number!)) }
            }
        }
        if !pairs.contains(where: { y0 - $0.y > 5 }) { pairs = labels.map { ($0.cy, $0.number!) } }
        let ups = pairs.filter { y0 - $0.y > 5 && $0.v > 0 }
        func fit(_ z: Double) -> [(y: Double, v: Double)] {
            var best: [(y: Double, v: Double)] = []
            for p in ups {
                let s = (p.v - z) / (y0 - p.y)
                if s <= 0 { continue }
                let ok = ups.filter { abs(z + s * (y0 - $0.y) - $0.v) <= max(0.6, $0.v * 0.035) }
                if ok.count > best.count { best = ok }
            }
            return best
        }
        var v0 = 0.0, k: Double?, used = fit(0)
        if let b = pairs.first(where: { abs($0.y - y0) < 6 }), b.v > 0, used.count < 2 {
            let alt = fit(b.v)
            if alt.count >= 2 && alt.count > used.count { used = alt; v0 = b.v }
        }
        if let t = used.min(by: { $0.y < $1.y }) {
            let z = v0
            var num = 0.0, den = 0.0
            for u in used { let h: Double = y0 - u.y; num += (u.v - z) * h; den += h * h }
            let slope: Double = num / den
            let byTop = (t.v - v0) / (y0 - t.y)
            k = abs(byTop / slope - 1) < 0.03 ? byTop : slope
        }

        // Totals printed on the bill
        func height(_ i: Int) -> Double { y0 - c.bars[i].y }
        let tallest = (0..<n).min { c.bars[$0].y < c.bars[$1].y }!
        let prev = (0..<n).first { c.bars[$0].slot == c.bars[n - 1].slot - 12 } ?? (n == 13 ? 0 : nil)
        var pins: [(i: Int, v: Double)] = []
        if let p = prev, let v = firstNumber(after: #"last\s*year\D{0,12}(\d[\d,]*\.\d+)"#, in: text) { pins.append((p, v)) }
        if let v = firstNumber(after: #"(?:this|current)\s*(?:year|month|period)\D{0,12}(\d[\d,]*\.\d+)"#, in: text) { pins.append((n - 1, v)) }
        let above = (0..<n).compactMap { i -> (i: Int, v: Double)? in
            let b = c.bars[i]
            let a = Double(b.x0) - 6, z = Double(b.x1) + 6
            for w in words {
                guard let v = w.number, w.cx > a, w.cx < z, w.y1 < b.edge + 3 else { continue }
                if w.y1 > b.edge - max(16, w.h * 1.6) { return (i: i, v: v) }
            }
            return nil
        }
        if Double(above.count) >= Double(n) * 0.6 { for a in above where !pins.contains(where: { $0.i == a.i }) { pins.append(a) } }
        var printed = false
        if pins.count >= 2 {
            let s = median(pins.map { $0.v / height($0.i) })
            if pins.filter({ abs($0.v / height($0.i) / s - 1) < 0.05 }).count >= 2, k == nil || v0 != 0 || abs(k! / s - 1) > 0.03 { k = s; v0 = 0; printed = true }
        }
        if used.count < 2 && !printed, let p = pins.first(where: { p in p.i == tallest && labels.contains { abs($0.number! - p.v) <= 0.5 } }) { k = p.v / height(p.i); printed = true }
        let good = k.map { k in pins.filter { abs($0.v - v0 - k * height($0.i)) <= max(k * 2.5, 0.035 * $0.v) } } ?? []
        if !good.isEmpty && v0 == 0 {
            var num = 0.0, den = 0.0
            for g in good { let h = height(g.i); num += g.v * h; den += h * h }
            k = num / den
        }
        for g in good { c.bars[g.i].printed = g.v }

        let highTick = c.ticks.last.flatMap { $0 <= topY + 3 ? $0 : nil }
        let refY = highTick ?? used.map(\.y).min() ?? topY
        var axis = Axis(y0: y0, y1: refY, v0: v0, v1: k.map { v0 + $0 * (y0 - refY) })
        if let t = good.first(where: { $0.i == tallest }), abs(c.bars[tallest].y - refY) < 2 { axis.v1 = t.v }

        let newestFirst = nameMonths(&c, words)
        let big = axis.v1 ?? 0
        let saysDaily = matches(text, #"daily|per\s*day|/\s*day|a\s*day"#) && big < 400
        let unit: UsageUnit = saysDaily ? .daily : matches(text, #"monthly|per\s*month"#) || big >= 150 ? .monthly : .daily
        return Interpretation(chart: c, axis: axis, unit: unit, checks: used.count, fromPrinted: printed, conflict: !pins.isEmpty && good.isEmpty, newestFirst: newestFirst)
    }

    private static func nameMonths(_ c: inout Chart, _ words: [Word]) -> Bool {
        let low: Double = c.y0 + max(70, Double(c.maxH) * 0.6), a = Double(c.left) - c.pitch, z = Double(c.right) + c.pitch, base = c.y0
        let below = words.filter { w -> Bool in w.cy > base && w.cy < low && w.cx > a && w.cx < z }
        var found: [(slot: Int, m: Int?, y: Int?)] = []
        for b in c.bars {
            var m: Int?, y: Int?
            for w in below.filter({ abs($0.cx - b.x) < c.pitch * 0.5 }).sorted(by: { $0.cy < $1.cy }) {
                let t = w.text.lowercased(), letters = t.filter(\.isLetter)
                if m == nil { m = months.firstIndex { letters.hasPrefix($0.lowercased()) } }
                let parts = t.split(whereSeparator: { "/-".contains($0) }).compactMap { Int($0) }
                if parts.count >= 2, (1...12).contains(parts[0]) { m = parts[0] - 1; y = parts[parts.count - 1] % 100 }
                else if y == nil, let v = Int(t.filter { $0.isASCII && $0.isNumber }), v > 0 { let q = v % 100; if (10..<60).contains(q) && (v < 100 || v / 100 == 20) { y = q } }
            }
            found.append((b.slot, m, y))
        }
        func mod(_ a: Int) -> Int { ((a % 12) + 12) % 12 }
        func floorDiv(_ a: Int) -> Int { Int((Double(a) / 12).rounded(.down)) }
        var votes: [[Int]: Int] = [:]
        for dir in [1, -1] { for f in found { if let m = f.m { votes[[dir, mod(m - dir * f.slot)], default: 0] += 1 } } }
        let have = found.filter { $0.m != nil }.count
        let win = votes.max { ($0.value, $0.key[0]) < ($1.value, $1.key[0]) }
        guard let win, win.value >= 2, Double(win.value) >= Double(have) * 0.6 else {
            for i in c.bars.indices { c.bars[i].label = found[i].m.map { months[$0] } ?? "Bar \(i + 1)" }
            return false
        }
        let dir = win.key[0], off = win.key[1]
        var years: [Int: Int] = [:]
        for f in found { if let y = f.y { years[y - floorDiv(off + dir * f.slot), default: 0] += 1 } }
        let yw = years.max { $0.value < $1.value }
        for i in c.bars.indices {
            let a = off + dir * c.bars[i].slot
            c.bars[i].label = months[mod(a)] + (yw.map { $0.value >= 2 ? " 20\(String(format: "%02d", $0.key + floorDiv(a)))" : "" } ?? "")
        }
        return dir < 0
    }
}
