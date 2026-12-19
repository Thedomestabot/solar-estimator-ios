import Foundation

/// The customer's name and service address, read from page one of a bill.
public struct BillInfo: Codable, Equatable, Sendable {
    public var name = "", address = ""
    public init(name: String = "", address: String = "") { self.name = name; self.address = address }
    public var isEmpty: Bool { name.isEmpty && address.isEmpty }

    static let suffix = #"(?:ST|STREET|DR|DRIVE|AVE|AVENUE|RD|ROAD|BLVD|BOULEVARD|LN|LANE|CT|COURT|WAY|PL|PLACE|CIR|CIRCLE|TER|TERRACE|PKWY|PARKWAY|HWY|HIGHWAY|TRL|TRAIL|LOOP|SQ|ROW|RUN|PATH|PT|POINT)"#
    static let street = #"\b(\d{1,6}\s+(?:[NSEW]\s+)?[A-Z0-9'.\- ]{1,40}?\s"# + suffix + #"\.?(?:\s+(?:APT|UNIT|STE|SPC|#)\s*[A-Z0-9-]+)?)\b"#
    static let city = #"^([A-Z][A-Z .'\-]{1,30}?),?\s+([A-Z]{2})\b(?:\s+(\d{5})(?:-\d{4})?)?$"#

    static func cells(_ page: String) -> [String] {
        page.split(separator: "\n").flatMap { $0.components(separatedBy: "  ") }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    static func first(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    /// Street and city from the cells after `start`. City is "Town, ST 12345" without a ZIP when the bill leaves it out.
    static func address(_ cells: [String], from start: Int) -> (street: String, city: String, zip: String)? {
        for i in start..<cells.count {
            guard let s = first(street, cells[i]) else { continue }
            for c in cells[(i + 1)..<min(cells.count, i + 4)] {
                if let m = first(city, c), !m[1].uppercased().hasPrefix("P.O") { return (s[1], "\(m[1]), \(m[2].uppercased())", m[3]) }
            }
        }
        return nil
    }

    public static func read(_ pages: [String]) -> BillInfo {
        guard let page = pages.first else { return BillInfo() }
        let c = cells(page)
        var info = BillInfo()
        let mailing = address(c, from: 0)
        if let label = c.firstIndex(where: { $0.range(of: "service address", options: .caseInsensitive) != nil }), var service = address(c, from: label) {
            // The same street as the mailing address: its city line is the cleaner one and has the ZIP
            if let m = mailing, m.street.lowercased() == service.street.lowercased() { service = m }
            info.address = format(service)
        } else if let m = mailing { info.address = format(m) }
        info.name = name(page.components(separatedBy: "\n"), c).map(person) ?? ""
        return info
    }

    static let notNames = ["account", "service", "customer service", "customer name", "bill", "billing", "correction", "amount", "due", "date", "statement", "stmt", "box", "edison", "energy", "electric", "power", "gas", "utility", "payment", "page", "total", "your", "please", "pay"]
    static func looksLikeName(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.range(of: #"^[A-Za-z][A-Za-z .,'\-&]{2,60}$"#, options: .regularExpression) != nil, t.split(whereSeparator: { $0 == " " || $0 == "," }).count >= 2 else { return false }
        let low = t.lowercased()
        return !notNames.contains { low.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }
    }

    /// "LAST, FIRST / Page 1 of 6" in the page header, else the line just above a street address.
    static func name(_ lines: [String], _ cells: [String]) -> String? {
        for (i, line) in lines.enumerated() {
            guard let m = first(#"^\s*(.+?)\s*/\s*(page\s+1\b.*)?$"#, line) else { continue }
            let onPage1 = !m[2].isEmpty || (i + 1 < lines.count && lines[i + 1].range(of: #"^\s*page\s+1\b"#, options: [.regularExpression, .caseInsensitive]) != nil)
            if onPage1, looksLikeName(m[1]) { return m[1] }
        }
        var found: [String] = []
        for (i, cell) in cells.enumerated() where i > 0 && first(street, cell) != nil && looksLikeName(cells[i - 1]) { found.append(cells[i - 1]) }
        return found.first { $0.contains(",") } ?? found.first
    }

    /// Address boiled down for spotting duplicates: street number, street name and ZIP, with "Street"/"St", punctuation and case ignored.
    public static func addressKey(_ address: String) -> String {
        let words = address.uppercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard let number = words.first(where: { $0.first?.isNumber == true }) else { return "" }
        let short = ["STREET": "ST", "AVENUE": "AVE", "AV": "AVE", "DRIVE": "DR", "ROAD": "RD", "BOULEVARD": "BLVD", "LANE": "LN", "COURT": "CT",
                     "PLACE": "PL", "CIRCLE": "CIR", "TERRACE": "TER", "PARKWAY": "PKWY", "HIGHWAY": "HWY", "WAY": "WY", "NORTH": "N", "SOUTH": "S", "EAST": "E", "WEST": "W"]
        guard let start = words.firstIndex(of: number) else { return "" }
        var street: [String] = []
        for w in words[(start + 1)...] {
            let x = short[w] ?? w
            street.append(x)
            if short.values.contains(x) && !["N", "S", "E", "W"].contains(x) { break }
            if street.count >= 5 { break }
        }
        let zip = words.last { $0.count == 5 && $0.allSatisfy(\.isNumber) } ?? ""
        return ([number] + street + [zip]).joined(separator: " ")
    }

    static func title(_ s: String) -> String {
        s.lowercased().split(separator: " ").map { w in w.count <= 2 && w.allSatisfy(\.isLetter) && ["ne", "nw", "se", "sw"].contains(String(w)) ? w.uppercased() : w.prefix(1).uppercased() + w.dropFirst() }.joined(separator: " ")
    }
    static func format(_ a: (street: String, city: String, zip: String)) -> String {
        let parts = a.city.split(separator: ",")
        let town = title(String(parts[0])), state = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        return "\(title(a.street)), \(town), \(state)" + (a.zip.isEmpty ? "" : " \(a.zip)")
    }
    /// "MARROQUIN, WALTER" becomes "Walter Marroquin".
    static func person(_ s: String) -> String {
        let parts = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return title(parts.count == 2 ? "\(parts[1]) \(parts[0])" : s.trimmingCharacters(in: .whitespaces))
    }
}

/// What Google's Solar API says about a roof, kept with the quote.
public struct RoofInsight: Codable, Equatable, Sendable {
    public struct Segment: Codable, Equatable, Sendable {
        public var pitch, azimuth, centerLat, centerLng, swLat, swLng, neLat, neLng: Double
        public var sunshine: [Double]
        var medianSun: Double { sunshine.count >= 6 ? sunshine[5] : 0 }
    }
    /// A place Google found for one of its own panels.
    public struct Spot: Codable, Equatable, Sendable { public var lat, lng: Double; public var landscape: Bool; public var segment: Int }
    public struct Corner: Equatable, Sendable { public var latitude, longitude: Double }
    public struct Placed: Equatable, Sendable { public var segment: Int; public var corners: [Corner] }

    public var maxArrayAreaMeters2: Double, maxPanelsGoogle: Int, maxSunshineHoursPerYear: Double
    public var sunshineQuantiles: [Double], roofAreaMeters2: Double, imageryQuality: String
    public var latitude: Double, longitude: Double
    public var segments: [Segment]?, spots: [Spot]?, googlePanel: [Double]?
    /// Roof planes traced from Google's height map, with their panels. Missing when only the basic roof data loaded.
    public var planes: [Plane]?
    /// The roof's outer edge as [latitude, longitude] points, when traced.
    public var outline: [[Double]]?

    public init(maxArrayAreaMeters2: Double, maxPanelsGoogle: Int, maxSunshineHoursPerYear: Double, sunshineQuantiles: [Double], roofAreaMeters2: Double, imageryQuality: String, latitude: Double, longitude: Double) {
        self.maxArrayAreaMeters2 = maxArrayAreaMeters2; self.maxPanelsGoogle = maxPanelsGoogle; self.maxSunshineHoursPerYear = maxSunshineHoursPerYear
        self.sunshineQuantiles = sunshineQuantiles; self.roofAreaMeters2 = roofAreaMeters2; self.imageryQuality = imageryQuality
        self.latitude = latitude; self.longitude = longitude
    }

    /// 69.4 × 44.6 in, 460 W.
    public static let panelWatts = 460.0
    public static let panelLong = 69.4 * 0.0254, panelShort = 44.6 * 0.0254
    public static let panelAreaMeters2 = panelLong * panelShort
    /// 1 ft from every roof edge and ridge.
    public static let setback = 0.3048
    static let gap = 0.02, allowance = 0.1

    public static func panels(forKw kw: Double) -> Int { Int((kw * 1000 / panelWatts).rounded(.up)) }

    /// Panels that fit with 1 ft setbacks, lined up with the house. Filled south first, then flat roofs, east, west and north last.
    public var layout: [Placed] {
        if let planes, !planes.isEmpty {
            return orderedPlanes.flatMap { p in p.panels.map { Placed(segment: p.segment, corners: $0.map { Corner(latitude: $0[0], longitude: $0[1]) }) } }
        }
        let key = "\(latitude),\(longitude),\(segments?.count ?? 0),\(spots?.count ?? 0)"
        if let hit = LayoutCache.shared.get(key) { return hit }
        let out = makeLayout()
        LayoutCache.shared.set(key, out)
        return out
    }

    /// Which way a roof faces, in fill order.
    public static func side(azimuth: Double, pitch: Double) -> Int {
        if pitch < 5 { return 1 }
        let a = (azimuth.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return (135..<225).contains(a) ? 0 : (45..<135).contains(a) ? 2 : (225..<315).contains(a) ? 3 : 4
    }

    func makeLayout() -> [Placed] {
        guard let segments, let spots, !segments.isEmpty else { return [] }
        let gl = googlePanel?.first ?? 1.879, gw = googlePanel?.last ?? 1.045
        let lat0 = latitude, lng0 = longitude, east = cos(lat0 * .pi / 180) * 111_320, north = 110_574.0
        func xy(_ la: Double, _ lo: Double) -> (Double, Double) { ((lo - lng0) * east, (la - lat0) * north) }
        func corner(_ p: (Double, Double)) -> Corner { Corner(latitude: lat0 + p.1 / north, longitude: lng0 + p.0 / east) }

        // The house's main direction, so every panel lines up with it
        var sx = 0.0, cx4 = 0.0
        for s in segments where s.pitch >= 5 {
            let w = max(1, Double(spots.filter { $0.segment == segments.firstIndex(of: s)! }.count))
            let t = (s.azimuth.truncatingRemainder(dividingBy: 90)) * 4 * .pi / 180
            sx += w * sin(t); cx4 += w * cos(t)
        }
        let axis = ((atan2(sx, cx4) * 180 / .pi / 4).truncatingRemainder(dividingBy: 90) + 90).truncatingRemainder(dividingBy: 90)
        func snap(_ az: Double) -> Double {
            (-1...4).map { axis + Double($0) * 90 }.min { abs(diff($0, az)) < abs(diff($1, az)) }!
        }
        func diff(_ a: Double, _ b: Double) -> Double { ((b - a + 540).truncatingRemainder(dividingBy: 360)) - 180 }

        let cell = 0.05, closeBy = 0.6, outBy = 0.3, sb = Self.setback, gap = Self.gap
        var found: [(side: Int, sun: Double, panels: [Placed])] = []
        for (i, s) in segments.enumerated() {
            let mine = spots.filter { $0.segment == i }
            guard !mine.isEmpty else { continue }
            let k = cos(s.pitch * .pi / 180), c = xy(s.centerLat, s.centerLng)
            let t0 = s.azimuth * .pi / 180, tr = (cos(t0), -sin(t0)), td = (sin(t0), cos(t0))
            let feet = mine.map { p -> (Double, Double, Double, Double) in let g = xy(p.lat, p.lng); return p.landscape ? (g.0, g.1, gl, gw) : (g.0, g.1, gw, gl) }
            let box0 = xy(s.swLat, s.swLng), box1 = xy(s.neLat, s.neLng)
            var best: [Placed] = []
            for angle in s.pitch >= 5 ? [snap(s.azimuth)] : [axis, axis + 90] {
                let t = angle * .pi / 180, r = (cos(t), -sin(t)), d = (sin(t), cos(t))
                func ground(_ u: Double, _ v: Double) -> (Double, Double) {
                    let g: Double = v * k
                    let x: Double = c.0 + u * r.0 + g * d.0
                    let y: Double = c.1 + u * r.1 + g * d.1
                    return (x, y)
                }
                func roof(_ p: (Double, Double)) -> (Double, Double) { let x = p.0 - c.0, y = p.1 - c.1; return (x * r.0 + y * r.1, (x * d.0 + y * d.1) / k) }
                // Where Google put panels, in this roof's own axes
                var pts: [(Double, Double)] = []
                for f in feet {
                    for su in [-1.0, 1] {
                        for sv in [-1.0, 1] {
                            let along = su * f.2 / 2, down = sv * f.3 / 2 * k
                            let gx: Double = f.0 + along * tr.0 + down * td.0
                            let gy: Double = f.1 + along * tr.1 + down * td.1
                            pts.append(roof((gx, gy)))
                        }
                    }
                }
                let u0 = pts.map(\.0).min()! - 1, u1 = pts.map(\.0).max()! + 1, v0 = pts.map(\.1).min()! - 1, v1 = pts.map(\.1).max()! + 1
                let nu = Int((u1 - u0) / cell) + 1, nv = Int((v1 - v0) / cell) + 1
                var m = [Bool](repeating: false, count: nu * nv)
                for iu in 0..<nu { for iv in 0..<nv {
                    let g = ground(u0 + Double(iu) * cell, v0 + Double(iv) * cell)
                    m[iu * nv + iv] = feet.contains { f in
                        let dx: Double = g.0 - f.0, dy: Double = g.1 - f.1
                        let along: Double = dx * tr.0 + dy * tr.1
                        let down: Double = (dx * td.0 + dy * td.1) / k
                        return abs(along) <= f.2 / 2 && abs(down) <= f.3 / 2
                    }
                } }
                // Join the gaps between Google's panels, reach toward the roof edge, stay inside the roof section
                m = Self.grow(m, nu, nv, Int((closeBy / cell).rounded()), set: true)
                m = Self.grow(m, nu, nv, Int((closeBy / cell).rounded()), set: false)
                m = Self.grow(m, nu, nv, Int((outBy / cell).rounded()), set: true)
                for iu in 0..<nu { for iv in 0..<nv {
                    let g = ground(u0 + Double(iu) * cell, v0 + Double(iv) * cell)
                    if g.0 < box0.0 || g.0 > box1.0 || g.1 < box0.1 || g.1 > box1.1 { m[iu * nv + iv] = false }
                } }
                var sum = [Int](repeating: 0, count: (nu + 1) * (nv + 1))
                let w = nv + 1
                for iu in 0..<nu {
                    for iv in 0..<nv {
                        let here = m[iu * nv + iv] ? 1 : 0
                        let up = sum[iu * w + iv + 1], left = sum[(iu + 1) * w + iv], both = sum[iu * w + iv]
                        sum[(iu + 1) * w + iv + 1] = here + up + left - both
                    }
                }
                func clear(_ u: Double, _ v: Double, _ a: Double, _ b: Double) -> Bool {
                    let i0 = Int(((u - sb - u0) / cell).rounded()), i1 = Int(((u + a + sb - u0) / cell).rounded())
                    let j0 = Int(((v - sb - v0) / cell).rounded()), j1 = Int(((v + b + sb - v0) / cell).rounded())
                    guard i0 >= 0, j0 >= 0, i1 < nu, j1 < nv else { return false }
                    let n = (i1 - i0 + 1) * (j1 - j0 + 1)
                    let all = sum[(i1 + 1) * w + j1 + 1], top = sum[i0 * w + j1 + 1], side = sum[(i1 + 1) * w + j0], both = sum[i0 * w + j0]
                    let got = all - top - side + both
                    return Double(got) >= Double(n) * 0.995
                }
                // Try every grid offset and both panel turns; keep the one that fits the most
                for (a, b) in [(Self.panelLong, Self.panelShort), (Self.panelShort, Self.panelLong)] {
                    for ou in stride(from: 0.0, to: a + gap, by: 0.1) {
                        for ov in stride(from: 0.0, to: b + gap, by: 0.1) {
                            var got: [(Double, Double)] = []
                            var u = u0 + ou
                            while u + a < u1 {
                                var v = v0 + ov
                                while v + b < v1 { if clear(u, v, a, b) { got.append((u, v)) }; v += b + gap }
                                u += a + gap
                            }
                            if got.count > best.count {
                                best = got.sorted { abs($0.1 - $1.1) > 0.01 ? $0.1 < $1.1 : $0.0 < $1.0 }.map { u, v in
                                    Placed(segment: i, corners: [ground(u, v), ground(u + a, v), ground(u + a, v + b), ground(u, v + b)].map(corner))
                                }
                            }
                        }
                    }
                }
            }
            found.append((Self.side(azimuth: s.azimuth, pitch: s.pitch), s.medianSun, best))
        }
        return found.sorted { $0.side != $1.side ? $0.side < $1.side : $0.sun > $1.sun }.flatMap(\.panels)
    }

    /// Grows (set) or shrinks the filled cells by `steps`, one cell sideways or up/down at a time.
    static func grow(_ m: [Bool], _ nu: Int, _ nv: Int, _ steps: Int, set: Bool) -> [Bool] {
        var cur = m
        for _ in 0..<steps {
            var next = cur
            for iu in 0..<nu { for iv in 0..<nv where cur[iu * nv + iv] != set {
                func at(_ a: Int, _ b: Int) -> Bool {
                    if a < 0 || b < 0 || a >= nu || b >= nv { return !set }
                    return cur[a * nv + b] == set
                }
                let near = at(iu - 1, iv) || at(iu + 1, iv) || at(iu, iv - 1) || at(iu, iv + 1)
                if near { next[iu * nv + iv] = set }
            } }
            cur = next
        }
        return cur
    }

    /// How many of these panels fit: the layout with setbacks, else Google's area.
    public var maxPanels: Int {
        let n = layout.count
        return n > 0 ? n : Int((maxArrayAreaMeters2 / Self.panelAreaMeters2).rounded(.down))
    }
    public var maxKw: Double { Double(maxPanels) * Self.panelWatts / 1000 }

    public enum Shade: String, Sendable { case good = "Good", okay = "Okay", bad = "Bad" }
    /// Sun on the best 30% of the roof, compared with the sunniest spot on it. Trees pull this down.
    public var sunShare: Double {
        guard sunshineQuantiles.count >= 11, maxSunshineHoursPerYear > 0 else { return 0 }
        return min(1, sunshineQuantiles[7] / maxSunshineHoursPerYear)
    }
    public var shade: Shade { sunShare >= 0.9 ? .good : sunShare >= 0.75 ? .okay : .bad }

    struct Response: Decodable {
        struct LatLng: Decodable { var latitude: Double; var longitude: Double }
        struct Box: Decodable { var sw: LatLng; var ne: LatLng }
        struct Stats: Decodable { var areaMeters2: Double?; var sunshineQuantiles: [Double]? }
        struct Seg: Decodable { var pitchDegrees: Double?; var azimuthDegrees: Double?; var stats: Stats?; var center: LatLng?; var boundingBox: Box? }
        struct Panel: Decodable { var center: LatLng; var orientation: String?; var segmentIndex: Int? }
        struct Potential: Decodable {
            var maxArrayPanelsCount: Int?, maxArrayAreaMeters2: Double?, maxSunshineHoursPerYear: Double?
            var panelHeightMeters: Double?, panelWidthMeters: Double?, wholeRoofStats: Stats?
            var roofSegmentStats: [Seg]?, solarPanels: [Panel]?
        }
        var center: LatLng?, imageryQuality: String?, solarPotential: Potential?
    }

    public static func decode(_ data: Data) throws -> RoofInsight {
        let r = try JSONDecoder().decode(Response.self, from: data)
        guard let p = r.solarPotential, let center = r.center else { throw URLError(.cannotParseResponse) }
        let panels = p.maxArrayPanelsCount ?? 0, gl = p.panelHeightMeters ?? 1.879, gw = p.panelWidthMeters ?? 1.045
        var out = RoofInsight(maxArrayAreaMeters2: p.maxArrayAreaMeters2 ?? Double(panels) * gl * gw, maxPanelsGoogle: panels,
                              maxSunshineHoursPerYear: p.maxSunshineHoursPerYear ?? 0, sunshineQuantiles: p.wholeRoofStats?.sunshineQuantiles ?? [],
                              roofAreaMeters2: p.wholeRoofStats?.areaMeters2 ?? 0, imageryQuality: r.imageryQuality ?? "", latitude: center.latitude, longitude: center.longitude)
        out.googlePanel = [gl, gw]
        out.segments = (p.roofSegmentStats ?? []).compactMap { s in
            guard let c = s.center, let b = s.boundingBox else { return nil }
            return Segment(pitch: s.pitchDegrees ?? 0, azimuth: s.azimuthDegrees ?? 0, centerLat: c.latitude, centerLng: c.longitude,
                           swLat: b.sw.latitude, swLng: b.sw.longitude, neLat: b.ne.latitude, neLng: b.ne.longitude, sunshine: s.stats?.sunshineQuantiles ?? [])
        }
        if out.segments?.count != p.roofSegmentStats?.count { out.segments = nil }       // indexes must line up with the spots
        out.spots = (p.solarPanels ?? []).compactMap { q in q.segmentIndex.map { Spot(lat: q.center.latitude, lng: q.center.longitude, landscape: q.orientation != "PORTRAIT", segment: $0) } }
        return out
    }

    static let fields = "center,imageryQuality,solarPotential.maxArrayPanelsCount,solarPotential.maxArrayAreaMeters2,solarPotential.maxSunshineHoursPerYear,solarPotential.panelHeightMeters,solarPotential.panelWidthMeters,solarPotential.wholeRoofStats,solarPotential.roofSegmentStats,solarPotential.solarPanels"

    public static func request(latitude: Double, longitude: Double, key: String) -> URLRequest {
        var u = URLComponents(string: "https://solar.googleapis.com/v1/buildingInsights:findClosest")!
        u.queryItems = [.init(name: "location.latitude", value: String(latitude)), .init(name: "location.longitude", value: String(longitude)),
                        .init(name: "requiredQuality", value: "MEDIUM"), .init(name: "fields", value: fields), .init(name: "key", value: key)]
        var r = URLRequest(url: u.url!)
        r.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        return r
    }
}

final class LayoutCache: @unchecked Sendable {
    static let shared = LayoutCache()
    private var store: [String: [RoofInsight.Placed]] = [:]
    private let lock = NSLock()
    func get(_ k: String) -> [RoofInsight.Placed]? { lock.lock(); defer { lock.unlock() }; return store[k] }
    func set(_ k: String, _ v: [RoofInsight.Placed]) { lock.lock(); store[k] = v; lock.unlock() }
}
