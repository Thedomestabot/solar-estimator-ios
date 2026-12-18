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

    /// Panels that fit with the setbacks, sunniest roof sections first.
    public var layout: [Placed] {
        guard let segments, let spots, !segments.isEmpty else { return [] }
        let gl = googlePanel?.first ?? 1.879, gw = googlePanel?.last ?? 1.045
        let lat0 = latitude, lng0 = longitude, east = cos(lat0 * .pi / 180) * 111_320, north = 110_574.0
        func xy(_ la: Double, _ lo: Double) -> (Double, Double) { ((lo - lng0) * east, (la - lat0) * north) }
        var out: [(sun: Double, placed: [Placed])] = []
        for (i, s) in segments.enumerated() {
            let t = s.azimuth * .pi / 180, d = (sin(t), cos(t)), r = (cos(t), -sin(t)), k = cos(s.pitch * .pi / 180)
            let c = xy(s.centerLat, s.centerLng)
            // Roof axes: u along the ridge, v down the slope, in meters on the roof surface
            func to(_ p: (Double, Double)) -> (Double, Double) { let x = p.0 - c.0, y = p.1 - c.1; return (x * r.0 + y * r.1, (x * d.0 + y * d.1) / k) }
            func back(_ u: Double, _ v: Double) -> Corner {
                let g = v * k, x = c.0 + u * r.0 + g * d.0, y = c.1 + u * r.1 + g * d.1
                return Corner(latitude: lat0 + y / north, longitude: lng0 + x / east)
            }
            let mine: [(Double, Double, Double, Double)] = spots.filter { $0.segment == i }.map { p in
                let (u, v) = to(xy(p.lat, p.lng)), (a, b) = p.landscape ? (gl, gw) : (gw, gl)
                return (u - a / 2, u + a / 2, v - b / 2, v + b / 2)
            }
            guard !mine.isEmpty else { continue }
            let box = [xy(s.swLat, s.swLng), xy(s.swLat, s.neLng), xy(s.neLat, s.swLng), xy(s.neLat, s.neLng)].map(to)
            let u0 = box.map(\.0).min()!, u1 = box.map(\.0).max()!, v0 = box.map(\.1).min()!, v1 = box.map(\.1).max()!
            let tol = Self.allowance, sb = Self.setback, gap = Self.gap
            func inside(_ u: Double, _ v: Double) -> Bool { mine.contains { u >= $0.0 - tol && u <= $0.1 + tol && v >= $0.2 - tol && v <= $0.3 + tol } }
            var best: [(Double, Double, Double, Double)] = []
            for (a, b) in [(Self.panelLong, Self.panelShort), (Self.panelShort, Self.panelLong)] {
                for ou in [0, a / 2] {
                    for ov in [0, b / 2] {
                        var got: [(Double, Double, Double, Double)] = [], u = u0 + sb + ou
                        while u + a <= u1 - sb + 1e-9 {
                            var v = v0 + sb + ov
                            while v + b <= v1 - sb + 1e-9 {
                                let pts = [(u, v), (u + a, v), (u, v + b), (u + a, v + b), (u + a / 2, v + b / 2)]
                                if pts.allSatisfy({ inside($0.0, $0.1) }) { got.append((u, v, a, b)) }
                                v += b + gap
                            }
                            u += a + gap
                        }
                        if got.count > best.count { best = got }
                    }
                }
            }
            out.append((s.medianSun, best.map { u, v, a, b in Placed(segment: i, corners: [back(u, v), back(u + a, v), back(u + a, v + b), back(u, v + b)]) }))
        }
        return out.sorted { $0.sun > $1.sun }.flatMap(\.placed)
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
