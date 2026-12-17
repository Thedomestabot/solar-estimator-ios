import CoreGraphics
import ImageIO
import XCTest
import SolarCore

final class EstimateTests: XCTestCase {
    func testMatchesWebsite() {
        var p = Project()
        p.yearlyKWh = 10200; p.pricePerKWh = 0.38; p.offsetPercent = 120
        p.needsRoof = true; p.roofSquares = 25; p.roofType = .tile; p.needsMPU = true
        p.miscDollar = 500; p.miscPpw = 0.1; p.batteries = 2; p.yearsInHome = 12
        p.systemSizeOverride = 8.82
        XCTAssertEqual(Estimate.suggestedSize(yearlyKWh: 10200, offsetPercent: 120), 8.82, accuracy: 0.011)
        let e = Estimate(p)
        for (got, want) in [(e.monthlyBill, 323.0), (e.yearlyBill, 3876), (e.systemKw, 8.82), (e.roofAdder, 18750), (e.batteryAdder, 24500), (e.totalAdders, 47250),
                            (e.totalCost, 71946), (e.cashPricePerKWh, 0.57), (e.cashMonthlyCost, 499.63), (e.cashSavings, 1609.34), (e.cashAverageMonthlySavings, 11.18),
                            (e.loans[0].monthlyPayment, 550.39), (e.loans[0].totalSavings, -5700.37), (e.loans[1].monthlyPayment, 614.42), (e.loans[2].totalSavings, -38399.83),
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
        for (got, want) in [(e.monthlyBill, 194.34), (e.systemKw, 4.95), (e.ppaMonthly, 120.60), (e.ppaSavings, 73.73), (e.ppaSavingsPercent, 37.94), (e.commission, 8910)] { XCTAssertEqual(got, want, accuracy: 0.011) }
    }

    func testTypedUsage() {
        let year = "41.03\n37.5302\n29.5398\n19.94\n10.2274\n12.502\n11.4404\n9.7157\n9.8724\n9.7156\n14.8123\n19.1725"
        for (text, want) in [("500", 6000.0), ("1,200", 14400), ("500 kWh", 6000), ("Average 650 kWh", 7800), ("622, 580", 7212), ("600\n500\n400", 6000), (year, 6858.98)] {
            XCTAssertEqual(UsageParser.parse(text)?.yearlyKWh ?? 0, want, accuracy: 0.02, text)
        }
        XCTAssertNil(UsageParser.parse("abc"))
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
