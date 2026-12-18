import CoreGraphics
import Foundation
import PDFKit
import Vision

/// One bar as shown for checking.
public struct MonthUsage: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var label: String, x: Double, width: Double, y: Double
    public var exact: Double?            // printed on the bill, or typed
    public var included = true
    public init(label: String, x: Double = 0, width: Double = 0, y: Double = 0, exact: Double? = nil, included: Bool = true) {
        self.label = label; self.x = x; self.width = width; self.y = y; self.exact = exact; self.included = included
    }
}

public struct BillReading: @unchecked Sendable {
    public enum Concern: Sendable { case none, noScale, oneScaleNumber, scaleConflict, fewBars }
    public var picture: CGImage          // the graph and a margin around it
    public var months: [MonthUsage]      // positions are in picture pixels
    public var axis: Axis
    public var unit: UsageUnit
    public var concern: Concern
    public var billRate: BillRate?       // from the PDF's text, when it has some
    public var info = BillInfo()

    /// A bar measured off the graph never goes past the top of the scale. Amounts printed on the bill or typed are kept as they are.
    public func value(_ m: MonthUsage) -> Double? { m.exact ?? axis.value(at: m.y).map { v in axis.capped ? axis.v1.map { min(v, max($0, axis.v0)) } ?? v : v } }
    public var monthsUnread: Bool { months.allSatisfy { $0.label.hasPrefix("Bar ") } }

    /// Names one bar from typed text such as "nov", "Nov 24" or "11/24", then fills in every other bar around it.
    @discardableResult
    public mutating func nameMonth(at index: Int, _ text: String) -> Bool {
        guard months.indices.contains(index), let typed = Self.parseMonth(text) else { return false }
        let gaps = zip(months.dropFirst(), months).map { $0.x - $1.x }.filter { $0 > 0 }, pitch = median(gaps)
        let year = typed.year ?? Int(months[index].label.suffix(4))
        let start = typed.month + 12 * (year ?? 0), allIn = included.count == months.count, origin = months[index].x
        for i in months.indices {
            let slot = pitch > 0 ? Int(((months[i].x - origin) / pitch).rounded()) : i - index
            let n = start + slot, m = ((n % 12) + 12) % 12
            months[i].label = Interpreter.months[m] + (year == nil ? "" : " \((n - m) / 12)")
        }
        if allIn { BillReader.skipRepeat(&months, newestFirst: false) }
        return true
    }

    static func parseMonth(_ text: String) -> (month: Int, year: Int?)? {
        let t = text.lowercased(), letters = String(t.filter(\.isLetter))
        let numbers = t.split { !($0.isASCII && $0.isNumber) }.compactMap { Int($0) }
        func full(_ y: Int?) -> Int? { y.flatMap { (10..<100).contains($0) ? 2000 + $0 : (2000..<2100).contains($0) ? $0 : nil } }
        if letters.count >= 3, let m = Interpreter.months.firstIndex(where: { letters.hasPrefix($0.lowercased()) }) { return (m, full(numbers.last)) }
        guard letters.isEmpty, let m = numbers.first, (1...12).contains(m) else { return nil }
        return (m - 1, numbers.count > 1 ? full(numbers.last) : nil)
    }

    public var included: [MonthUsage] { months.filter(\.included) }
    public var usageMonths: [UsageMonth] {
        included.compactMap { m in value(m).map { UsageMonth(label: m.label, kWh: $0 * (unit == .daily ? Estimate.daysPerMonth : 1)) } }
    }
    public var yearlyKWh: Double? {
        let v = included.compactMap(value)
        guard !v.isEmpty else { return nil }
        return v.reduce(0, +) / Double(v.count) * 12 * (unit == .daily ? Estimate.daysPerMonth : 1)
    }
}

public enum BillReaderError: LocalizedError {
    case unreadable, noGraph, locked
    public var errorDescription: String? {
        switch self {
        case .unreadable: "That file could not be opened."
        case .locked: "That PDF has a password. Take a screenshot of the graph instead."
        case .noGraph: "No usage graph was found. Get closer, so the graph fills most of the picture."
        }
    }
}

public enum BillReader {
    static let maxSide = 2400.0

    /// A whole bill PDF: the graph from the best page, and the cost per kWh from the text.
    public static func read(pdfData: Data) throws -> BillReading {
        guard let doc = PDFDocument(data: pdfData), let ref = doc.documentRef else { throw BillReaderError.unreadable }
        if doc.isLocked { throw BillReaderError.locked }
        let text = billText(pdf: doc)
        var r = try read(pdf: ref)
        r.billRate = BillRate.read(text); r.info = BillInfo.read(text)
        return r
    }

    /// Page text from the PDF, else read off the page pictures (scanned PDFs).
    public static func billText(pdf doc: PDFDocument) -> [String] {
        let count = min(doc.pageCount, 8)
        let text = (0..<count).map { doc.page(at: $0)?.string ?? "" }
        if BillRate.read(text) != nil || !BillInfo.read(text).isEmpty { return text }
        guard let ref = doc.documentRef else { return text }
        return (1...max(1, count)).compactMap { ref.page(at: $0).flatMap(render) }.map { (try? textLines($0)) ?? "" }
    }

    /// From the PDF's text, else from reading the page pictures (scanned PDFs).
    public static func billRate(pdf doc: PDFDocument) -> BillRate? {
        let count = min(doc.pageCount, 8)
        _ = count
        return BillRate.read(billText(pdf: doc))
    }

    /// Reads the text on photos or scans of the bill, first page first.
    public static func billRate(images: [CGImage]) -> BillRate? {
        BillRate.read(images.prefix(8).map { (try? textLines($0)) ?? "" })
    }

    /// Page text rebuilt as lines, left to right, so a label and its amount stay together.
    public static func textLines(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let runs = (request.results ?? []).compactMap { o in o.topCandidates(1).first.map { (box: o.boundingBox, text: $0.string) } }
            .sorted { $0.box.midY > $1.box.midY }
        var lines: [(mid: Double, height: Double, runs: [(x: Double, text: String)])] = []
        for r in runs {
            if let i = lines.indices.last, abs(lines[i].mid - r.box.midY) < min(lines[i].height, r.box.height) * 0.5 {
                lines[i].runs.append((r.box.minX, r.text))
            } else { lines.append((r.box.midY, r.box.height, [(r.box.minX, r.text)])) }
        }
        return lines.map { $0.runs.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ") }.joined(separator: "\n")
    }

    /// Photos or a multi-page scan: the graph from the page that shows one best, the cost per kWh from all of them.
    public static func read(images: [CGImage]) throws -> BillReading {
        guard !images.isEmpty else { throw BillReaderError.unreadable }
        let best = images.count == 1 ? images[0] : images.max { a, b in
            func q(_ i: CGImage) -> Double { PixelImage(i, scale: min(1, 1100 / Double(max(i.width, i.height)))).map(ChartDetector.quality) ?? 0 }
            return q(a) < q(b)
        }!
        var r = try read(best)
        let text = images.prefix(8).map { (try? textLines($0)) ?? "" }
        r.billRate = BillRate.read(text); r.info = BillInfo.read(text)
        return r
    }

    public static func read(pdf: CGPDFDocument) throws -> BillReading {
        var best: (score: Double, image: CGImage)?
        for n in 1...max(1, min(10, pdf.numberOfPages)) {
            guard let page = pdf.page(at: n), let image = render(page), let px = PixelImage(image) else { continue }
            let s = ChartDetector.quality(px)
            if s > (best?.score ?? -1) { best = (s, image) }
        }
        guard let best else { throw BillReaderError.unreadable }
        return try read(best.image)
    }

    static func render(_ page: CGPDFPage) -> CGImage? {
        let box = page.getBoxRect(.cropBox), turned = page.rotationAngle % 180 != 0
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width > 0, size.height > 0 else { return nil }
        let s = min(1800 / size.width, maxSide / size.height), w = Int(size.width * s), h = Int(size.height * s)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: s, y: s)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    /// The picture must already be upright (apply photo orientation first).
    public static func read(_ source: CGImage) throws -> BillReading {
        let side = Double(max(source.width, source.height))
        guard var px = PixelImage(source, scale: min(1, maxSide / side)), var image = px.cgImage else { throw BillReaderError.unreadable }

        // Photos are rarely level
        let small = min(1, 1100 / Double(max(image.width, image.height)))
        func quality(_ deg: Double) -> Double { PixelImage(image, scale: small, degrees: deg).map(ChartDetector.quality) ?? 0 }
        let flat = quality(0)
        var angle = 0.0, top = flat
        for t in [-4.0, -3, -2, -1, 1, 2, 3, 4] { let v = quality(t); if v > top { top = v; angle = t } }
        for step in [0.5, 0.25] { for t in [angle - step, angle + step] { let v = quality(t); if v > top { top = v; angle = t } } }
        func turn(_ deg: Double) { if let p = PixelImage(image, degrees: deg), let i = p.cgImage { px = p; image = i } }
        if angle != 0 && top > flat * 1.08 { turn(angle) }
        var charts = ChartDetector.detect(px)
        for _ in 0..<2 {
            guard let s = charts.first?.slope, abs(s) > 0.0012, abs(s) < 0.05 else { break }
            turn(-atan(s) * 180 / .pi)
            charts = ChartDetector.detect(px)
        }
        guard let chart = charts.first else { throw BillReaderError.noGraph }

        let w = Double(chart.right - chart.left), h = chart.y0 - chart.topY
        func box(_ l: Double, _ r: Double, _ t: Double, _ b: Double) -> CGRect {
            CGRect(x: Double(chart.left) - l, y: chart.topY - t, width: w + l + r, height: h + t + b).integral
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let words = try readText(image, chart, box(w * 0.45 + 60, w * 0.3 + 60, h * 1.1 + 70, h * 0.7 + 60))
        let r = Interpreter.run(chart, words)

        let view = box(w * 0.2 + 20, w * 0.1 + 12, h * 0.5 + 16, h * 0.35 + 20)
        guard let picture = image.cropping(to: view) else { throw BillReaderError.unreadable }
        var months = r.chart.bars.map { MonthUsage(label: $0.label, x: $0.x - view.minX, width: Double($0.x1 - $0.x0), y: $0.y - view.minY, exact: $0.printed) }
        skipRepeat(&months, newestFirst: r.newestFirst)
        var axis = r.axis
        axis.capped = axis.v1 != nil && axis.y1 <= (r.chart.bars.map(\.y).min() ?? 0) + 3
        axis.y0 -= view.minY; axis.y1 -= view.minY
        let concern: BillReading.Concern = axis.v1 == nil ? .noScale : r.conflict ? .scaleConflict
            : r.checks < 2 && !r.fromPrinted ? .oneScaleNumber : months.count < 12 ? .fewBars : .none
        return BillReading(picture: picture, months: months, axis: axis, unit: r.unit, concern: concern)
    }

    /// A 13-bar graph shows the same month twice. Leave out the newest one.
    static func skipRepeat(_ m: inout [MonthUsage], newestFirst: Bool) {
        guard m.count >= 13 else { return }
        func name(_ s: String) -> String? { s.hasPrefix("Bar ") ? nil : String(s.prefix(3)) }
        let a = name(m[0].label), z = name(m[m.count - 1].label)
        if (a != nil && a == z) || (a == nil && z == nil && m.count == 13) { m[newestFirst ? 0 : m.count - 1].included = false }
    }

    static func readText(_ image: CGImage, _ chart: Chart, _ box: CGRect) throws -> [Word] {
        guard var crop = PixelImage(image, crop: box).map({ InkMap($0).flattened }) else { return [] }
        // Hide the bars so they are not mistaken for letters
        func blank(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int) {
            let a = max(0, x0 - Int(box.minX)), b = min(crop.width, x1 - Int(box.minX)), t = max(0, y0 - Int(box.minY)), e = min(crop.height, y1 - Int(box.minY))
            guard a < b, t < e else { return }
            for y in t..<e { for i in (y * crop.width + a) * 4..<(y * crop.width + b) * 4 { crop.rgba[i] = 255 } }
        }
        for b in chart.bars { blank(b.x0 - 3, b.x1 + 4, b.top - 3, chart.base + 3) }
        if let x = chart.axisX { blank(x - 10, x + 4, Int(box.minY), Int(chart.y0) + 4) }
        guard let clean = crop.cgImage else { return [] }

        func pass(_ region: CGRect, _ scale: Double) throws -> [Word] {
            guard let img = PixelImage(clean, crop: region, scale: scale)?.cgImage else { return [] }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            request.minimumTextHeight = 0.004
            try VNImageRequestHandler(cgImage: img).perform([request])
            var out: [Word] = []
            for o in request.results ?? [] {
                guard let t = o.topCandidates(1).first, t.confidence > 0.2 else { continue }
                let s = t.string
                for piece in s.split(separator: " ") {
                    let b = (try? t.boundingBox(for: piece.startIndex..<piece.endIndex))??.boundingBox ?? o.boundingBox
                    out.append(Word(text: String(piece), x0: b.minX * region.width + region.minX + box.minX, y0: (1 - b.maxY) * region.height + region.minY + box.minY,
                                    x1: b.maxX * region.width + region.minX + box.minX, y1: (1 - b.minY) * region.height + region.minY + box.minY))
                }
            }
            return out
        }
        let full = CGRect(x: 0, y: 0, width: clean.width, height: clean.height)
        var words = try pass(full, max(1, min(4, 2800 / full.width)))

        // A second, closer look at the scale when few of its numbers were read
        let edge = chart.axisX.flatMap { $0 < chart.left ? Double($0) - 9 : nil } ?? Double(chart.left) - 4
        let labels = words.filter { $0.x1 < edge + 12 && $0.number != nil && $0.y0 < chart.y0 + 12 && $0.y1 > chart.topY - 12 }
        if labels.count < max(2, min(4, chart.ticks.count + 1)) {
            let strip = CGRect(x: edge - max(70, chart.pitch * 2.2) - box.minX, y: chart.topY - 16 - box.minY, width: max(70, chart.pitch * 2.2), height: chart.y0 + 30 - chart.topY).integral.intersection(full)
            if strip.width > 8, strip.height > 8 {
                let more = try pass(strip, min(6, 1800 / strip.height)).filter { $0.number != nil }
                words.removeAll { w in more.contains { abs($0.cy - w.cy) < 8 && $0.x0 < w.x1 + 4 && w.x0 < $0.x1 + 4 } }
                words += more
            }
        }
        // And at the month names
        let named = words.filter { w in w.cy > chart.y0 && Interpreter.months.contains { w.text.lowercased().hasPrefix($0.lowercased()) } }
        if named.count * 2 < chart.bars.count {
            let tall = max(50, chart.pitch * 1.6)
            let strip = CGRect(x: Double(chart.left) - chart.pitch - box.minX, y: chart.y0 + 3 - box.minY, width: Double(chart.right - chart.left) + chart.pitch * 2, height: tall).integral.intersection(full)
            if strip.width > 20, strip.height > 8 {
                let more = try pass(strip, min(6, 3600 / strip.width))
                words.removeAll { $0.cy > chart.y0 + 3 && $0.cy < chart.y0 + 3 + tall }
                words += more
            }
        }
        return words
    }
}
