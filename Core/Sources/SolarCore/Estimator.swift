import Foundation

public enum UsageUnit: String, Codable, Sendable { case daily, monthly }
public enum RoofType: String, Codable, CaseIterable, Sendable {
    case comp, tile
    public var costPerSquare: Double { self == .comp ? 550 : 750 }
}

/// Everything entered for one customer. Saved as is.
public struct Project: Codable, Equatable, Sendable {
    public var yearlyKWh = 0.0
    public var usageNote = ""
    public var pricePerKWh = 0.34
    public var offsetPercent = 100.0
    public var systemSizeOverride: Double?
    public var needsRoof = false
    public var roofSquares = 25.0
    public var roofType = RoofType.comp
    public var needsMPU = false
    public var miscDollar = 0.0
    public var miscPpw = 0.0
    public var batteries = 0
    public var adderOverride: Double?
    public var selectedPpw: Double?
    public var yearsInHome = 25
    public init() {}
}

public struct LoanRow: Sendable { public let years, monthlyPayment, totalSavings, averageMonthlySavings: Double }

/// Same formulas and constants as the Solar Estimator website.
public struct Estimate: Sendable {
    public static let daysPerMonth = 30.417
    public static let ppwRange = 4.5...9.0
    public static let mpuCost = 3500.0
    static let rates: [(rate: Double, ppw: Double)] = [(0.33, 8.49), (0.29, 7.66), (0.25, 6.83), (0.211, 6.02)]

    public let monthlyKWh, monthlyBill, yearlyBill, systemKw: Double
    public let roofAdder, mpuAdder, batteryAdder, itemizedAdders, totalAdders: Double
    public let basePpw, ppw, totalCost, commission: Double
    public let years: Int
    public let utilityTotal, utilityMonthlyFinalYear: Double
    public let cashPricePerKWh, roiYears, cashSavings, cashAverageMonthlySavings, cashMonthlyCost: Double
    public let loans: [LoanRow]
    public let ppaRate, ppaPpw, ppaMonthly, ppaSavings, ppaSavingsPercent: Double
    public let ppaTotalSavings, ppaAverageMonthlySavings, ppaMonthlyFinalYear: Double
    public let utilityMonthlyYear5, ppaMonthlyYear5: Double

    public static func batteryCost(_ count: Int) -> Double { count <= 0 ? 0 : 13000 + 11500 * Double(count - 1) }

    public static func suggestedSize(yearlyKWh: Double, offsetPercent: Double) -> Double {
        ((yearlyKWh / 365 / 3.8) * max(0, offsetPercent) / 100 * 100).rounded() / 100
    }

    public init(_ p: Project) {
        let yearly = p.yearlyKWh, offset = max(0, p.offsetPercent / 100)
        monthlyKWh = yearly / 12
        yearlyBill = yearly * p.pricePerKWh
        monthlyBill = yearlyBill / 12
        systemKw = p.systemSizeOverride ?? Self.suggestedSize(yearlyKWh: yearly, offsetPercent: p.offsetPercent)

        roofAdder = p.needsRoof ? p.roofSquares * p.roofType.costPerSquare : 0
        mpuAdder = p.needsMPU ? Self.mpuCost : 0
        batteryAdder = Self.batteryCost(p.batteries)
        itemizedAdders = roofAdder + mpuAdder + p.miscDollar + batteryAdder
        totalAdders = p.adderOverride ?? itemizedAdders

        let watts = systemKw * 1000, range = Self.ppwRange
        basePpw = systemKw > 0 ? totalAdders / watts + 2.7 + p.miscPpw : 0
        let startPpw = basePpw == 0 ? range.lowerBound : basePpw
        ppw = min(range.upperBound, max(range.lowerBound, p.selectedPpw ?? startPpw))
        totalCost = ppw * watts
        commission = (ppw - basePpw) * watts

        years = max(1, p.yearsInHome)
        let n = Double(years), months = n * 12, offsetKWh = yearly * offset
        let bill = yearlyBill
        utilityTotal = (0..<years).reduce(0) { $0 + bill * pow(1.08, Double($1)) }
        utilityMonthlyFinalYear = bill * pow(1.08, n - 1) / 12

        cashPricePerKWh = offsetKWh > 0 ? (totalCost + batteryAdder * 0.5) / (offsetKWh * n) : 0
        roiYears = monthlyBill > 0 ? totalCost / (monthlyBill * 12) : 0
        cashSavings = utilityTotal - totalCost
        cashAverageMonthlySavings = cashSavings / months
        cashMonthlyCost = totalCost / months

        let cost = totalCost, utility = utilityTotal
        loans = [(30.5, 7.65), (20.5, 8.54), (10.5, 12.35)].map { term, factor in
            let payment = cost / 1000 * factor
            let savings = utility - payment * 12 * min(n, term)
            return LoanRow(years: term, monthlyPayment: payment, totalSavings: savings, averageMonthlySavings: savings / months)
        }

        let chosen = ppw
        let match = Self.rates.reduce(Self.rates[0]) { abs(chosen - $1.ppw) < abs(chosen - $0.ppw) ? $1 : $0 }
        ppaRate = match.rate
        ppaPpw = match.ppw
        ppaMonthly = offsetKWh * match.rate / 12
        ppaSavings = monthlyBill - ppaMonthly
        ppaSavingsPercent = monthlyBill > 0 ? ppaSavings / monthlyBill * 100 : 0
        let ppaTotal = (0..<years).reduce(0) { $0 + offsetKWh * match.rate * pow(1.0359, Double($1)) }
        ppaTotalSavings = utilityTotal - ppaTotal
        ppaAverageMonthlySavings = ppaTotalSavings / months
        ppaMonthlyFinalYear = offsetKWh * match.rate * pow(1.0359, n - 1) / 12
        utilityMonthlyYear5 = monthlyBill * pow(1.08, 5)
        ppaMonthlyYear5 = ppaMonthly * pow(1.0359, 5)
    }

    public var roiText: String {
        guard roiYears.isFinite, roiYears > 0 else { return "0 yr" }
        var y = Int(roiYears), m = Int(((roiYears - Double(y)) * 12).rounded(.up))
        if m == 12 { y += 1; m = 0 }
        return "\(y) yr \(m) mo"
    }
}

public struct ParsedUsage: Equatable, Sendable { public let yearlyKWh: Double; public let note: String }

public enum UsageParser {
    /// One number is an average month. Twelve or more small numbers are a year of daily averages.
    public static func parse(_ text: String) -> ParsedUsage? {
        let values = text.split(whereSeparator: \.isNewline).flatMap { numbers(in: String($0)) }.filter { $0 > 0 }
        guard !values.isEmpty else { return nil }
        let mean = values.reduce(0, +) / Double(values.count)
        let daily = values.count >= 12 && mean < 150
        let note = daily ? "Read as \(values.count) months of kWh per day."
            : values.count == 1 ? "Read as your average monthly kWh."
            : "Read as \(values.count) monthly totals, averaged."
        return ParsedUsage(yearlyKWh: mean * 12 * (daily ? Estimate.daysPerMonth : 1), note: note)
    }

    static func numbers(in line: String) -> [Double] {
        let text = line.trimmingCharacters(in: .whitespaces)
        if text.range(of: #"^\D*\d{1,2},\d{3}(\.\d+)?\D*$"#, options: .regularExpression) != nil {
            return [Double(text.filter { $0.isASCII && ($0.isNumber || $0 == ".") }) ?? 0]
        }
        var found: [Double] = [], rest = text[...]
        while let r = rest.range(of: #"\d+(\.\d+)?"#, options: .regularExpression) {
            if let v = Double(rest[r]) { found.append(v) }
            rest = rest[r.upperBound...]
        }
        if let first = text.first, first.isLetter { return Array(found.suffix(1)) }
        return found
    }
}
