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
        // "LAST, FIRST / Page 1 of 6", else the line just above the mailing street
        if let m = first(#"^\s*([A-Z][A-Z .,'\-&]{2,60}?)\s*/\s*page\s+1\b"#, page.components(separatedBy: "\n").first { $0.range(of: "page 1", options: .caseInsensitive) != nil } ?? "") {
            info.name = person(m[1])
        } else if let m = mailing, let i = c.firstIndex(where: { first(street, $0)?[1] == m.street }), i > 0, c[i - 1].range(of: #"^[A-Za-z][A-Za-z .,'\-&]{2,60}$"#, options: .regularExpression) != nil {
            info.name = person(c[i - 1])
        }
        return info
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
    public var maxArrayAreaMeters2: Double, maxPanelsGoogle: Int, maxSunshineHoursPerYear: Double
    public var sunshineQuantiles: [Double], roofAreaMeters2: Double, imageryQuality: String
    public var latitude: Double, longitude: Double

    public init(maxArrayAreaMeters2: Double, maxPanelsGoogle: Int, maxSunshineHoursPerYear: Double, sunshineQuantiles: [Double], roofAreaMeters2: Double, imageryQuality: String, latitude: Double, longitude: Double) {
        self.maxArrayAreaMeters2 = maxArrayAreaMeters2; self.maxPanelsGoogle = maxPanelsGoogle; self.maxSunshineHoursPerYear = maxSunshineHoursPerYear
        self.sunshineQuantiles = sunshineQuantiles; self.roofAreaMeters2 = roofAreaMeters2; self.imageryQuality = imageryQuality
        self.latitude = latitude; self.longitude = longitude
    }

    /// 69.4 × 44.6 in, 460 W.
    public static let panelWatts = 460.0
    public static let panelAreaMeters2 = (69.4 * 0.0254) * (44.6 * 0.0254)

    public static func panels(forKw kw: Double) -> Int { Int((kw * 1000 / panelWatts).rounded(.up)) }

    /// How many of these panels fit where Google would place panels.
    public var maxPanels: Int { Int((maxArrayAreaMeters2 / Self.panelAreaMeters2).rounded(.down)) }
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
        struct Stats: Decodable { var areaMeters2: Double?; var sunshineQuantiles: [Double]? }
        struct Potential: Decodable {
            var maxArrayPanelsCount: Int?, maxArrayAreaMeters2: Double?, maxSunshineHoursPerYear: Double?
            var panelHeightMeters: Double?, panelWidthMeters: Double?, wholeRoofStats: Stats?
        }
        var center: LatLng?, imageryQuality: String?, solarPotential: Potential?
    }

    public static func decode(_ data: Data) throws -> RoofInsight {
        let r = try JSONDecoder().decode(Response.self, from: data)
        guard let p = r.solarPotential, let center = r.center else { throw URLError(.cannotParseResponse) }
        let panels = p.maxArrayPanelsCount ?? 0
        let area = p.maxArrayAreaMeters2 ?? Double(panels) * (p.panelHeightMeters ?? 1.879) * (p.panelWidthMeters ?? 1.045)
        return RoofInsight(maxArrayAreaMeters2: area, maxPanelsGoogle: panels, maxSunshineHoursPerYear: p.maxSunshineHoursPerYear ?? 0,
                           sunshineQuantiles: p.wholeRoofStats?.sunshineQuantiles ?? [], roofAreaMeters2: p.wholeRoofStats?.areaMeters2 ?? 0,
                           imageryQuality: r.imageryQuality ?? "", latitude: center.latitude, longitude: center.longitude)
    }

    public static func request(latitude: Double, longitude: Double, key: String) -> URLRequest {
        var u = URLComponents(string: "https://solar.googleapis.com/v1/buildingInsights:findClosest")!
        u.queryItems = [.init(name: "location.latitude", value: String(latitude)), .init(name: "location.longitude", value: String(longitude)),
                        .init(name: "requiredQuality", value: "MEDIUM"), .init(name: "key", value: key)]
        var r = URLRequest(url: u.url!)
        r.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        return r
    }
}
