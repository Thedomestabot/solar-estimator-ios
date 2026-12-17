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
        p.nodes = 1
        let e = Estimate(p, plan: .loan)
        XCTAssertEqual(e.nodeYearlyKWh, 4161, accuracy: 0.01)                   // 475 W all year
        XCTAssertEqual(e.totalYearlyKWh, 11019.98, accuracy: 0.01)
        XCTAssertEqual(e.systemKw, 7.95, accuracy: 0.011)
        XCTAssertEqual(e.monthlyBill, before.monthlyBill, accuracy: 0.001)      // still today's bill
        XCTAssertEqual(e.billWithNode, 11019.98 * 0.34 / 12, accuracy: 0.01)
        XCTAssertEqual(e.totalAdders, 20000)
        XCTAssertEqual(e.cashSavings, e.utilityTotal - e.totalCost + 400 * 300, accuracy: 0.01)
        p.nodeGuaranteeYears = 5
        XCTAssertEqual(Estimate(p).cashSavings, e.utilityTotal - e.totalCost + 400 * 60, accuracy: 0.01)
        XCTAssertTrue(p.nodeIncomeGuaranteed); p.nodeIncome = 500; XCTAssertFalse(p.nodeIncomeGuaranteed); p.nodeIncome = 400
        for load in NodeLoad.allCases { print("node", load, "= \(load.watts * 0.72) kWh per 30 days") }
        let ppa = Estimate(p, plan: .ppa)                                       // nodes never touch a PPA
        XCTAssertEqual(ppa.systemKw, ppaBefore.systemKw); XCTAssertEqual(ppa.nodeMonthlyIncome, 0); XCTAssertEqual(ppa.totalAdders, 0)
        XCTAssertEqual(ppa.ppaMonthly, ppaBefore.ppaMonthly, accuracy: 0.001)
    }

    func testOpensOldQuotes() throws {
        let old = #"{"yearlyKWh":6000,"usageNote":"","pricePerKWh":0.4,"offsetPercent":110,"needsRoof":false,"roofSquares":25,"roofType":"comp","needsMPU":true,"miscDollar":0,"miscPpw":0,"batteries":1,"yearsInHome":20}"#
        let p = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
        XCTAssertEqual(p.pricePerKWh, 0.4); XCTAssertEqual(p.batteries, 1); XCTAssertEqual(p.nodes, 0); XCTAssertEqual(p.nodeIncome, 400)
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
    func testTiltedPhoto() throws { check(try BillReader.read(image("tilted.jpg")), bill, within: 0.35) }
    func testPDF() throws { check(try BillReader.read(pdf: CGPDFDocument(url("scan.pdf") as CFURL)!), bill, within: 0.2) }
    func testColourMonthly() throws {
        let r = try BillReader.read(image("color.png"))
        check(r, [820, 760, 611, 540, 433, 390, 455, 508, 470, 402, 377, 489], within: 6)
        XCTAssertEqual(r.unit, .monthly)
        XCTAssertEqual(r.included.count, 12)
    }
}
