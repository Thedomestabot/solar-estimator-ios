import Foundation

/// The customer's cost per kWh, from the text of a bill PDF: this period's new charges divided by the kWh used.
/// Amounts carried from earlier bills (past due, balance forward) are never counted.
public struct BillRate: Codable, Equatable, Sendable {
    public var charges: Double, kWh: Double
    public var chargesFrom: String, kWhFrom: String
    public var rate: Double { charges / kWh }

    public init(charges: Double, kWh: Double, chargesFrom: String, kWhFrom: String) {
        self.charges = charges; self.kWh = kWh; self.chargesFrom = chargesFrom; self.kWhFrom = kWhFrom
    }

    static let money = #"\$\s?(-?[\d,]+\.\d{2})"#

    /// `pages` holds the text of each page, first page first.
    public static func read(_ pages: [String]) -> BillRate? {
        if let r = readLines(pages) { return r }
        // Some PDFs put a label and its amount on separate lines
        return readLines(pages.map { $0.replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression) })
    }

    static func readLines(_ pages: [String]) -> BillRate? {
        guard let first = pages.first, let c = charges(first, later: Array(pages.dropFirst())),
              let k = kWh(pages.joined(separator: "\n")), k.value > 0 else { return nil }
        let r = BillRate(charges: c.value, kWh: k.value, chargesFrom: c.from, kWhFrom: k.from)
        return (0.05...1.5).contains(r.rate) ? r : nil
    }

    static func number(_ s: Substring) -> Double { Double(s.replacingOccurrences(of: ",", with: "")) ?? 0 }

    static func matches(_ pattern: String, _ text: String) -> [[Substring]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
            (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { text[$0] } ?? "" }
        }
    }

    /// "Your new charges", "Total new charges", "Current charges" and the like, each with its amount on the same line.
    static func labeled(_ page: String) -> [(value: Double, label: String)] {
        let label = #"(?<![a-z])((?:your|total)\s+(?:new\s+|current\s+)?charges|(?:new|current)\s+charges)(?:\s+this\s+(?:period|month))?[^$\n]{0,140}?"# + money
        var out: [(Double, String)] = []
        for line in page.split(separator: "\n").map(String.init) {
            guard let re = try? NSRegularExpression(pattern: label, options: .caseInsensitive) else { return [] }
            for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let whole = Range(m.range, in: line), let l = Range(m.range(at: 1), in: line), let v = Range(m.range(at: 2), in: line) else { continue }
                let before = line[line.index(whole.lowerBound, offsetBy: -min(14, line.distance(from: line.startIndex, to: whole.lowerBound)))..<whole.lowerBound].lowercased()
                if ["sub", "owe", "due", "past", "previous"].contains(where: before.contains) { continue }
                out.append((number(line[v]), String(line[l])))
            }
        }
        return out
    }

    static func charges(_ first: String, later: [String]) -> (value: Double, from: String)? {
        // 1. The first page's new charges. The largest one, since a total above the graph may cover only part of the bill.
        if let best = labeled(first).max(by: { $0.value < $1.value }) { return (best.value, "\"\(best.label)\" on page 1") }
        // 2. The amount due, less anything carried from earlier bills
        if let due = matches(#"amount\s+due[^$\n]{0,140}?"# + money, first).first {
            func amounts(_ p: String) -> [Double] { matches("(?:" + p + #")[^$\n]{0,140}?"# + money, first).map { number($0[1]) } }
            let carried = amounts(#"balance\s+forward|past\s+due(?:\s+(?:amount|balance))?|unpaid\s+balance|prior\s+balance"#)
            let earlier = carried.isEmpty ? max(0, amounts(#"previous\s+balance"#).reduce(0, +) - amounts(#"payments?(?:\s+received)?"#).map(abs).reduce(0, +)) : carried.reduce(0, +)
            return (number(due[1]) - earlier, "amount due, less any earlier balance")
        }
        // 3. The largest new charges on any other page
        if let best = later.flatMap(labeled).max(by: { $0.value < $1.value }) { return (best.value, "\"\(best.label)\" on a later page") }
        return nil
    }

    static func kWh(_ text: String) -> (value: Double, from: String)? {
        let rules = [
            (#"total\s+(?:electricity|energy|usage)[^\n]{0,50}?kwh[^\d\n]{0,12}([\d,]+(?:\.\d+)?)"#, "total kWh used"),
            (#"total\s+(?:usage|kwh used|kwh)[^\d\n]{0,20}([\d,]+(?:\.\d+)?)\s*kwh"#, "total kWh used"),
            (#"\b(\d[\d,]{2,}(?:\.\d+)?)\s*kwh\s*"# + money + #"\s*energy\s+charges"#, "kWh above the graph"),
        ]
        for (p, from) in rules { if let m = matches(p, text).first { return (number(m[1]), from) } }
        if let y = matches(#"this\s+year:?\s*([\d.]+)"#, text).first, let d = matches(#"\((\d{2})\s+days\)"#, text).first {
            return (number(y[1]) * number(d[1]), "daily average × \(d[1]) days")
        }
        return nil
    }
}
