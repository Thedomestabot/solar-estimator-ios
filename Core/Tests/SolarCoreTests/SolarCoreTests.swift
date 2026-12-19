import CoreGraphics
import ImageIO
import PDFKit
import XCTest
import SolarCore

final class EstimateTests: XCTestCase {
    func testMatchesWebsite() {
        var p = Project()
        p.yearlyKWh = 10200; p.pricePerKWh = 0.38; p.offsetPercent = 120
        p.needsRoof = true; p.roofSquares = 25; p.roofType = .tile; p.needsMPU = true
        p.miscDollar = 500; p.miscPpw = 0.1; p.batteries = 2; p.yearsInHome = 12
        p.systemSizeOverride = 8.82; p.prepaidPPA = false
        XCTAssertEqual(Estimate.suggestedSize(yearlyKWh: 10200, offsetPercent: 120), 8.82, accuracy: 0.011)
        let e = Estimate(p)
        for (got, want) in [(e.monthlyBill, 323.0), (e.yearlyBill, 3876), (e.systemKw, 8.82), (e.roofAdder, 18750), (e.batteryAdder, 24500), (e.totalAdders, 47250),
                            (e.totalCost, 71946), (e.cashPricePerKWh, 0.57), (e.cashMonthlyCost, 499.63), (e.cashSavings, 1609.34), (e.cashAverageMonthlySavings, 11.18),
                            (e.loans[0].monthlyPayment, 772.70), (e.loans[1].monthlyPayment, 693.82), (e.loans[0].totalSavings, -37712.78),
                            (e.ppaRate, 0.33), (e.ppaMonthly, 336.60), (e.ppaSavings, -13.60), (e.ppaSavingsPercent, -4.21), (e.ppaTotalSavings, 14271.14),
                            (e.ppaMonthlyFinalYear, 496.15), (e.utilityMonthlyYear5, 474.59), (e.ppaMonthlyYear5, 401.52), (e.commission, 0)] {
            XCTAssertEqual(got, want, accuracy: 0.006)
        }
        XCTAssertEqual(e.basePpw, 8.157, accuracy: 0.001)
        XCTAssertEqual(e.roiText, "18 yr 7 mo")
    }

    func testSampleBill() {
        var p = Project(); p.yearlyKWh = 6858.98
        let e = Estimate(p)
        for (got, want) in [(e.monthlyBill, 194.34), (e.systemKw, 4.95), (e.ppaMonthly, 120.60), (e.ppaSavings, 73.73), (e.ppaSavingsPercent, 37.94), (e.commission, 8910), (e.commissionPerKw, 1800)] { XCTAssertEqual(got, want, accuracy: 0.011) }
    }

    func testLoanPayments() {
        XCTAssertEqual(Estimate.loanPayment(100000, apr: 6.99, years: 20), 774.70, accuracy: 0.01)
        XCTAssertEqual(Estimate.loanPayment(100000, apr: 12.99, years: 15), 1264.58, accuracy: 0.01)
    }

    func testPPAStepsBuildCommission() {
        var p = Project(); p.yearlyKWh = 6858.98
        var last = 0.0
        for i in Estimate.ppaCard.indices {
            p.ppaStep = i
            let e = Estimate(p, plan: .ppa)
            XCTAssertEqual(e.ppw, Estimate.ppaCard[i].ppw)
            XCTAssertEqual(e.commission, (e.ppw - 2.7) * 4950, accuracy: 0.01)
            XCTAssertEqual(e.commissionPerKw, e.commission / e.systemKw, accuracy: 0.01)
            XCTAssertGreaterThan(e.commission, last); last = e.commission
        }
    }

    func testDataNode() {
        var p = Project(); p.yearlyKWh = 6858.98
        let before = Estimate(p), ppaBefore = Estimate(p, plan: .ppa)
        p.nodes = 1; p.prepaidPPA = false
        let e = Estimate(p, plan: .loan)
        XCTAssertEqual(e.nodeYearlyKWh, 4161, accuracy: 0.01)                   // 475 W all year
        XCTAssertEqual(e.totalYearlyKWh, 11019.98, accuracy: 0.01)
        XCTAssertEqual(e.systemKw, 7.95, accuracy: 0.011)
        XCTAssertEqual(e.monthlyBill, before.monthlyBill, accuracy: 0.001)      // still today's bill
        XCTAssertEqual(e.billWithNode, 11019.98 * 0.34 / 12, accuracy: 0.01)
        XCTAssertEqual(e.totalAdders, 22500)
        XCTAssertEqual(e.cashSavings, e.utilityTotal - e.totalCost + 400 * 300, accuracy: 0.01)
        XCTAssertTrue(p.nodeIncomeGuaranteed); p.nodeIncome = 500; XCTAssertFalse(p.nodeIncomeGuaranteed); p.nodeIncome = 400
        for load in NodeLoad.allCases { print("node", load, "= \(load.watts * 0.72) kWh per 30 days") }
        let ppa = Estimate(p, plan: .ppa)                                       // nodes never touch a PPA
        XCTAssertEqual(ppa.systemKw, ppaBefore.systemKw); XCTAssertEqual(ppa.nodeMonthlyIncome, 0); XCTAssertEqual(ppa.totalAdders, 0)
        XCTAssertEqual(ppa.ppaMonthly, ppaBefore.ppaMonthly, accuracy: 0.001)
    }

    func testPrepaidPPA() {
        var p = Project(); p.yearlyKWh = 6858.98; p.nodes = 1
        for plan in [Plan.cash, .loan] {
            let e = Estimate(p, plan: plan)
            XCTAssertEqual(e.totalCost, e.price * 0.7, accuracy: 0.01)
            XCTAssertEqual(e.commission, (e.ppw - e.basePpw) * e.systemKw * 1000, accuracy: 0.01)
            XCTAssertEqual(e.loans[1].monthlyPayment, Estimate.loanPayment(e.price * 0.7, apr: 9.99, years: 20), accuracy: 0.01)
        }
        XCTAssertEqual(Estimate(p, plan: .ppa).subsidy, 0)
        for apr in [6.99, 9.99, 12.99] { for k in [0.0, 1000, 2000] {
            var q = Project(); q.yearlyKWh = 6858.98; q.nodes = 1; q.loanAPR = apr
            q.selectedPpw = Estimate(q, plan: .loan).basePpw + k / 1000
            let e = Estimate(q, plan: .loan)
            print("cover = apr \(apr) perkW \(Int(k)) size \(e.systemKw) price \(Int(e.price)) pays \(Int(e.totalCost)) loan20 \(e.loans[1].monthlyPayment) left \(400 - e.loans[1].monthlyPayment)")
        } }
    }

    func testNodeSwitch() {
        var p = Project(); p.yearlyKWh = 6858.98
        let home = Estimate(p, plan: .loan)
        p.nodes = 1; p.nodesEnabled = false
        let off = Estimate(p, plan: .loan)
        XCTAssertEqual(off.systemKw, home.systemKw); XCTAssertEqual(off.totalCost, home.totalCost); XCTAssertEqual(off.nodeMonthlyIncome, 0)
        // A typed size grows with the node and returns without it
        p.systemSizeOverride = 5; p.systemSizeBasis = 6858.98; p.nodesEnabled = true
        XCTAssertEqual(Estimate(p).systemKw, 5 * 11019.98 / 6858.98, accuracy: 0.01)
        p.nodesEnabled = false
        XCTAssertEqual(Estimate(p).systemKw, 5, accuracy: 0.001)
    }

    func testOpensOldQuotes() throws {
        let old = #"{"yearlyKWh":6000,"usageNote":"","pricePerKWh":0.4,"offsetPercent":110,"needsRoof":false,"roofSquares":25,"roofType":"comp","needsMPU":true,"miscDollar":0,"miscPpw":0,"batteries":1,"yearsInHome":20}"#
        let p = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
        XCTAssertEqual(p.pricePerKWh, 0.4); XCTAssertEqual(p.batteries, 1); XCTAssertEqual(p.nodes, 0); XCTAssertEqual(p.nodeIncome, 400); XCTAssertFalse(p.prepaidPPA);  XCTAssertEqual(p.nodePrice, 22500)
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)), p)
    }

    func testTypedUsage() {
        let year = "41.03\n37.5302\n29.5398\n19.94\n10.2274\n12.502\n11.4404\n9.7157\n9.8724\n9.7156\n14.8123\n19.1725"
        for (text, want) in [("500", 6000.0), ("1,200", 14400), ("500 kWh", 6000), ("Average 650 kWh", 7800), ("622, 580", 7212), ("600\n500\n400", 6000), (year, 6858.98)] {
            XCTAssertEqual(UsageParser.parse(text)?.yearlyKWh ?? 0, want, accuracy: 0.02, text)
        }
        XCTAssertNil(UsageParser.parse("abc"))
    }
}

final class BillRateTests: XCTestCase {
    func pages(_ kind: String) throws -> [String] {
        let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent("bill-text-\(kind).txt")
        return try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\u{0C}")
    }
    func check(_ p: [String], _ charges: Double, _ kWh: Double, _ note: String) {
        guard let r = BillRate.read(p) else { return XCTFail("no rate: \(note)") }
        print("rate =", note, r.charges, r.chargesFrom, r.kWh, r.kWhFrom, r.rate)
        XCTAssertEqual(r.charges, charges, accuracy: 0.001, note); XCTAssertEqual(r.kWh, kWh, accuracy: 0.001, note)
    }
    func testEdisonBill() throws {
        for kind in ["raw", "layout"] {
            let p = try pages(kind)
            check(p, 755.28, 1728, kind)
            XCTAssertEqual(BillRate.read(p)!.rate, 0.43708, accuracy: 0.0001)
            var v = p; v[0] = v[0].replacingOccurrences(of: #"Your new charges *\$755.28\n"#, with: "", options: .regularExpression)
            check(v, 755.28, 1728, "\(kind), no new charges line")       // the $489.63 above the graph is only part
            var due = v; due[0] = due[0].replacingOccurrences(of: "Balance forward", with: "Past due amount").replacingOccurrences(of: "$0.00", with: "$300.00").replacingOccurrences(of: "Amount due $755.28", with: "Amount due $1,055.28")
            check(due, 755.28, 1728, "\(kind), past due left out")
            var graph = p.map { $0.replacingOccurrences(of: #"Total electricity you used this month in kWh *1,728|1728 kWh *\$524.27 *Energy Charges"#, with: "", options: .regularExpression) }
            graph[0] = graph[0] + ""
            check(graph, 755.28, 1728, "\(kind), kWh from the graph")
        }
        XCTAssertNil(BillRate.read(["Nothing useful here"]))
        // Label and amount on separate lines
        let split = try pages("raw").map { $0.replacingOccurrences(of: "Your new charges $755.28", with: "Your new charges\n$755.28") }
        check(split, 755.28, 1728, "split lines")
    }

    func testNameAndAddress() throws {
        for kind in ["raw", "layout"] {
            let info = BillInfo.read(try pages(kind))
            XCTAssertEqual(info.name, "Customer Sample", kind)
            XCTAssertEqual(info.address, "100 Main St, Anytown, CA 90000", kind)
        }
        // Name split from its page number, or no page header at all
        let raw = try pages("raw")
        var split = raw; split[0] = split[0].replacingOccurrences(of: "SAMPLE, CUSTOMER / Page 1 of 6", with: "SAMPLE, CUSTOMER /\nPage 1 of 6")
        XCTAssertEqual(BillInfo.read(split).name, "Customer Sample")
        var none = raw; none[0] = none[0].replacingOccurrences(of: "SAMPLE, CUSTOMER / Page 1 of 6\n", with: "")
        XCTAssertEqual(BillInfo.read(none).name, "Customer Sample")
        let other = BillInfo.read(["JANE Q DOE\n2450 N OAK AVE APT 4\nSPRINGFIELD IL 62704\nAccount 123"])
        XCTAssertEqual(other.name, "Jane Q Doe"); XCTAssertEqual(other.address, "2450 N Oak Ave Apt 4, Springfield, IL 62704")
    }

    func testRoof() throws {
        let json = #"{"center":{"latitude":34.0,"longitude":-117.9},"imageryQuality":"HIGH","solarPotential":{"maxArrayPanelsCount":40,"maxArrayAreaMeters2":78.5,"maxSunshineHoursPerYear":1900,"panelHeightMeters":1.879,"panelWidthMeters":1.045,"wholeRoofStats":{"areaMeters2":160,"sunshineQuantiles":[300,700,900,1100,1300,1500,1650,1750,1800,1850,1900]}}}"#
        let r = try RoofInsight.decode(Data(json.utf8))
        XCTAssertEqual(RoofInsight.panelAreaMeters2, 1.99693, accuracy: 0.0001)
        XCTAssertEqual(r.maxPanels, 39); XCTAssertEqual(r.maxKw, 17.94, accuracy: 0.001)
        XCTAssertEqual(r.shade, .good)                                        // 1750 / 1900
        XCTAssertEqual(RoofInsight.panels(forKw: 6.54), 15); XCTAssertEqual(RoofInsight.panels(forKw: 4.6), 10)
        let real = try RoofInsight.decode(Data(contentsOf: fixture("roof.json")))
        let layout = real.layout
        print("roof = \(layout.count) panels with setbacks, Google \(real.maxPanelsGoogle), shade \(real.shade) \(real.sunShare)")
        XCTAssertTrue((27...33).contains(layout.count), "\(layout.count)")
        XCTAssertEqual(real.maxPanels, layout.count)
        XCTAssertEqual(layout.first?.segment, 2)                              // south-facing section comes first
        let segs = real.segments!, order = layout.map { RoofInsight.side(azimuth: segs[$0.segment].azimuth, pitch: segs[$0.segment].pitch) }
        XCTAssertEqual(order, order.sorted(), "south, flat, east, west, north")
        // Every panel lines up with the house
        let turns = layout.map { p -> Double in
            let c = p.corners, dx = (c[1].longitude - c[0].longitude) * cos(c[0].latitude * .pi / 180) * 111_320, dy = (c[1].latitude - c[0].latitude) * 110_574
            return ((atan2(dy, dx) * 180 / .pi).truncatingRemainder(dividingBy: 90) + 90).truncatingRemainder(dividingBy: 90)
        }
        XCTAssertLessThan(turns.max()! - turns.min()!, 0.5, "\(turns)")
        let a = layout[0].corners, side = hypot((a[1].longitude - a[0].longitude) * cos(a[0].latitude * .pi / 180) * 111_320, (a[1].latitude - a[0].latitude) * 110_574)
        XCTAssertTrue(abs(side - RoofInsight.panelLong) < 0.01 || abs(side - RoofInsight.panelShort) < 0.01, "\(side)")
        var shady = r; shady.sunshineQuantiles[7] = 1500; XCTAssertEqual(shady.shade, .okay)
        shady.sunshineQuantiles[7] = 1200; XCTAssertEqual(shady.shade, .bad)
    }

    func fixture(_ name: String) -> URL { Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent(name) }

    func testTextPDF() throws {
        let doc = try XCTUnwrap(PDFDocument(url: fixture("bill-text.pdf")))
        print("pdfkit page 1 =", (doc.page(at: 0)?.string ?? "").split(separator: "\n").filter { $0.lowercased().contains("charges") || $0.contains("$755") }.prefix(6))
        let r = try XCTUnwrap(BillReader.billRate(pdf: doc))
        XCTAssertEqual(r.charges, 755.28, accuracy: 0.001); XCTAssertEqual(r.kWh, 1728, accuracy: 0.001)
    }

    func testPagePictures() throws {
        func image(_ n: String) -> CGImage { CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(fixture(n) as CFURL, nil)!, 0, nil)! }
        XCTAssertEqual(BillInfo.read([try BillReader.textLines(image("bill-page1.png"))]).address, "100 Main St, Anytown, CA 90000")
        let r = try XCTUnwrap(BillReader.billRate(images: [image("bill-page1.png"), image("bill-page4.png")]))
        print("rate = pictures", r.charges, r.chargesFrom, r.kWh, r.kWhFrom)
        XCTAssertEqual(r.charges, 755.28, accuracy: 0.001); XCTAssertEqual(r.kWh, 1728, accuracy: 0.001)
        XCTAssertNil(BillReader.billRate(images: [image("bill-page4.png")]))   // the graph page alone shows only part of the charges
    }
}

final class BillReaderTests: XCTestCase {
    let bill = [41.03, 37.53, 29.54, 19.94, 10.23, 12.50, 11.44, 9.72, 9.87, 9.72, 14.81, 19.17, 26.45]

    func url(_ name: String) -> URL { Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent(name) }
    func image(_ name: String) -> CGImage { CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url(name) as CFURL, nil)!, 0, nil)! }
    func check(_ r: BillReading, _ want: [Double], within: Double) {
        print(r.months.map { "\($0.label)=\(String(format: "%.2f", r.value($0) ?? -1))\($0.included ? "" : " (skipped)")" }.joined(separator: ", "), r.unit, r.concern, "top", r.axis.v1 ?? -1, "year", r.yearlyKWh ?? -1)
        XCTAssertEqual(r.months.count, want.count)
        print("months", r.months.map(\.label) == r.months.indices.map { "Bar \($0 + 1)" } ? "NOT READ" : "read", "= ok")
        for (m, w) in zip(r.months, want) { XCTAssertEqual(r.value(m) ?? -1, w, accuracy: within, m.label) }
    }

    func testBill() throws {
        let r = try BillReader.read(image("bill.jpg"))
        check(r, bill, within: 0.15)
        XCTAssertEqual(r.included.count, 12)
        XCTAssertEqual(r.months.first?.label, "Aug 2024")
        XCTAssertEqual(r.included.last?.label, "Jul 2025")
        XCTAssertEqual(r.unit, .daily)
        XCTAssertEqual(r.yearlyKWh ?? 0, 6859, accuracy: 25)
        var p = Project(); p.months = r.usageMonths
        let table = p.calendarMonths
        print("table =", table.map { "\($0.label) \($0.kWh)" }.joined(separator: ", "))
        XCTAssertEqual(table.map { String($0.label.prefix(3)) }, ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"])
        XCTAssertEqual(table.reduce(0) { $0 + $1.kWh }, Int(r.yearlyKWh!.rounded()))
    }
    func testTypingOneMonthFillsTheRest() throws {
        var r = try BillReader.read(image("bill.jpg"))
        let names = r.months.map(\.label)
        for i in r.months.indices { r.months[i].label = "Bar \(i + 1)"; r.months[i].included = true }
        XCTAssertTrue(r.monthsUnread)
        XCTAssertFalse(r.nameMonth(at: 3, "xyz"))
        XCTAssertTrue(r.nameMonth(at: 3, "nov"))
        XCTAssertEqual(r.months.map(\.label), names.map { String($0.prefix(3)) })
        XCTAssertEqual(r.included.count, 12); XCTAssertFalse(r.months[12].included)
        for text in ["Nov 24", "november 2024", "11/24"] { XCTAssertTrue(r.nameMonth(at: 3, text)); XCTAssertEqual(r.months.map(\.label), names, text) }
        r.nameMonth(at: 0, "Jul")                       // a correction keeps the year
        XCTAssertEqual(r.months[0].label, "Jul 2024"); XCTAssertEqual(r.months[12].label, "Jul 2025")
    }
    func testScaleCapsBars() throws {
        var r = try BillReader.read(image("bill.jpg"))
        XCTAssertTrue(r.axis.capped); XCTAssertFalse(try BillReader.read(image("color.png")).axis.capped)
        r.months[5].exact = nil; r.months[5].y = r.axis.y1 - 40           // dragged above the top of the scale
        XCTAssertEqual(r.value(r.months[5]) ?? 0, r.axis.v1 ?? -1, accuracy: 0.0001)
        r.months[5].exact = 60; XCTAssertEqual(r.value(r.months[5]), 60)  // typed stays
    }
    func testTiltedPhoto() throws { check(try BillReader.read(image("tilted.jpg")), bill, within: 0.35) }
    func testPDF() throws { check(try BillReader.read(pdf: CGPDFDocument(url("scan.pdf") as CFURL)!), bill, within: 0.2) }
    func testColourMonthly() throws {
        let r = try BillReader.read(image("color.png"))
        check(r, [820, 760, 611, 540, 433, 390, 455, 508, 470, 402, 377, 489], within: 6)
        XCTAssertEqual(r.unit, .monthly)
        XCTAssertEqual(r.included.count, 12)
    }
}

final class AddressTests: XCTestCase {
    func testDuplicateAddresses() {
        let a = BillInfo.addressKey("100 Main Street, Anytown, CA 90000")
        XCTAssertEqual(a, BillInfo.addressKey("100 MAIN ST ANYTOWN CA 90000"))
        XCTAssertEqual(a, BillInfo.addressKey("100 main st., Anytown CA 90000-1234"))
        XCTAssertNotEqual(a, BillInfo.addressKey("102 Main St, Anytown, CA 90000"))
        XCTAssertNotEqual(a, BillInfo.addressKey("100 Main St, Othertown, CA 90001"))
        XCTAssertEqual(BillInfo.addressKey(""), "")
    }
}

final class RoofPlaneTests: XCTestCase {
    func fixture(_ name: String) -> URL { Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent(name) }

    func testGeoTIFF() throws {
        let a = try GeoTIFF.read(Data(contentsOf: fixture("dsm.tif")))        // deflate, float predictor, tiles
        let b = try GeoTIFF.read(Data(contentsOf: fixture("dsm-lzw.tif")))    // LZW, float predictor, strips
        let c = try GeoTIFF.read(Data(contentsOf: fixture("dsm-raw.tif")))    // no compression
        let m = try GeoTIFF.read(Data(contentsOf: fixture("mask.tif")))       // LZW bytes
        XCTAssertEqual(a.width, 400); XCTAssertEqual(a.height, 400); XCTAssertEqual(a.epsg, 32611)
        XCTAssertEqual(a.pixelX, 0.1, accuracy: 1e-9)
        XCTAssertEqual(a[200, 200], 5.808999061584473, accuracy: 1e-6)
        XCTAssertEqual(a[10, 350], 0.20398204028606415, accuracy: 1e-6)
        XCTAssertEqual(a.values, b.values); XCTAssertEqual(a.values, c.values)
        XCTAssertEqual(m.values.filter { $0 > 0 }.count, 17397)
        let (la, lo) = a.latLng(col: 200, row: 200)
        XCTAssertEqual(la, 34.0, accuracy: 2e-6); XCTAssertEqual(lo, -118.0, accuracy: 2e-6)
    }

    func run(_ house: String, _ dsmName: String, _ maskName: String) throws -> RoofInsight {
        var roof = try RoofInsight.decode(Data(contentsOf: fixture(house)))
        let dsm = try GeoTIFF.read(Data(contentsOf: fixture(dsmName))), mask = try GeoTIFF.read(Data(contentsOf: fixture(maskName)))
        let start = Date()
        let found = RoofPlanes.find(dsm: dsm, mask: mask, roof: roof)
        roof.planes = found.planes; roof.outline = found.outline
        print("planes \(house) = \(roof.orderedPlanes.map { "\(Int($0.azimuth ?? 0))°:\($0.panels.count)/\($0.outline.count)pts" }) outline \(found.outline.count)pts total \(roof.layout.count) in \(Date().timeIntervalSince(start))s")
        draw(roof, dsm, name: house.replacingOccurrences(of: ".json", with: ""), blocked: found.blocked)
        return roof
    }

    func testPlanes() throws {
        let roof = try run("house.json", "dsm.tif", "mask.tif")
        let planes = roof.orderedPlanes
        XCTAssertGreaterThanOrEqual(planes.count, 5)
        XCTAssertEqual(planes.first?.side, 0, "south plane first")
        XCTAssertGreaterThanOrEqual(planes.first?.panels.count ?? 0, 9, "south filled around the vent")
        XCTAssertTrue((28...48).contains(roof.layout.count), "\(roof.layout.count)")
        XCTAssertEqual(roof.maxPanels, roof.layout.count)
        XCTAssertTrue(planes.allSatisfy { $0.outline.count >= 3 })
        XCTAssertTrue((4...10).contains(roof.outline?.count ?? 0), "\(roof.outline?.count ?? 0)")
        let again = try JSONDecoder().decode(RoofInsight.self, from: JSONEncoder().encode(roof))
        XCTAssertEqual(again.layout.count, roof.layout.count)
    }

    func testRoughRoof() throws {
        let roof = try run("house3.json", "dsm3.tif", "mask3.tif")
        XCTAssertLessThanOrEqual(roof.orderedPlanes.count, 14, "rough roof should not shatter into pieces")
        XCTAssertGreaterThan(roof.layout.count, 25)
        // Every panel square to the house: edges at the same angle (mod 90°)
        let turns = roof.layout.map { p -> Double in
            let c = p.corners, dx = (c[1].longitude - c[0].longitude) * cos(c[0].latitude * .pi / 180) * 111_320, dy = (c[1].latitude - c[0].latitude) * 110_574
            return ((atan2(dy, dx) * 180 / .pi).truncatingRemainder(dividingBy: 90) + 90).truncatingRemainder(dividingBy: 90)
        }
        XCTAssertLessThan(turns.max()! - turns.min()!, 0.5, "\(turns)")
        // ... and square to the outline's edges (house turned 7°)
        XCTAssertEqual(turns[0], 7, accuracy: 2)
    }

    func testHarderHouse() throws {
        let roof = try run("house2.json", "dsm2.tif", "mask2.tif")
        XCTAssertGreaterThanOrEqual(roof.orderedPlanes.count, 7)
        XCTAssertTrue((6...14).contains(roof.outline?.count ?? 0), "outline \(roof.outline?.count ?? 0)")
        XCTAssertGreaterThan(roof.layout.count, 30)
    }

    /// Saves a picture of the traced roof for checking by eye (CI only).
    func draw(_ roof: RoofInsight, _ dsm: GeoGrid, name: String, blocked: [Bool] = []) {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        guard let dir = ProcessInfo.processInfo.environment["ROOF_SHOTS"] else { return }
        let w = dsm.width, h = dsm.height, scale = 2
        guard let ctx = CGContext(data: nil, width: w * scale, height: h * scale, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let lo = dsm.values.filter { $0.isFinite }.min() ?? 0, hi = dsm.values.filter { $0.isFinite }.max() ?? 1
        for r in 0..<h {
            for c in 0..<w {
                let g = CGFloat((dsm.values[r * w + c] - lo) / max(0.01, hi - lo))
                let b = !blocked.isEmpty && blocked[r * w + c]
                ctx.setFillColor(CGColor(red: b ? 0.9 : g, green: b ? 0.1 : g, blue: b ? 0.1 : g, alpha: 1))
                ctx.fill(CGRect(x: c * scale, y: (h - 1 - r) * scale, width: scale, height: scale))
            }
        }
        // lat/lng -> pixel (straight-line over the small area)
        let a = dsm.latLng(col: 0, row: 0), b = dsm.latLng(col: Double(w), row: 0), d = dsm.latLng(col: 0, row: Double(h))
        func pt(_ ll: [Double]) -> CGPoint {
            let ex = (b.0 - a.0, b.1 - a.1), ey = (d.0 - a.0, d.1 - a.1), q = (ll[0] - a.0, ll[1] - a.1)
            let det = ex.0 * ey.1 - ex.1 * ey.0
            let col = (q.0 * ey.1 - q.1 * ey.0) / det * Double(w), row = (ex.0 * q.1 - ex.1 * q.0) / det * Double(h)
            return CGPoint(x: col * Double(scale), y: (Double(h) - row) * Double(scale))
        }
        func path(_ pts: [[Double]]) { guard let f = pts.first else { return }; ctx.move(to: pt(f)); pts.dropFirst().forEach { ctx.addLine(to: pt($0)) }; ctx.closePath() }
        for (i, p) in roof.layout.enumerated() {
            path(p.corners.map { [$0.latitude, $0.longitude] })
            ctx.setFillColor(i < 16 ? CGColor(red: 0.15, green: 0.4, blue: 0.95, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 0.25)); ctx.fillPath()
        }
        ctx.setLineWidth(1.5); ctx.setStrokeColor(CGColor(red: 1, green: 0.85, blue: 0, alpha: 1))
        ctx.setLineWidth(3); ctx.setStrokeColor(CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1))
        if let o = roof.outline { path(o); ctx.strokePath() }
        guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir).appendingPathComponent("\(name).png") as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
        #endif
    }
}
