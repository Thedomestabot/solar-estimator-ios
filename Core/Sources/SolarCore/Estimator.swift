import Foundation

public enum UsageUnit: String, Codable, Sendable { case daily, monthly }
public enum RoofType: String, Codable, CaseIterable, Sendable {
    case comp, tile
    public var costPerSquare: Double { self == .comp ? 550 : 750 }
}

public enum Plan: String, CaseIterable, Identifiable, Codable, Sendable {
    case cash = "Cash", loan = "Loan", ppa = "PPA"
    public var id: Self { self }
    /// Data nodes are sold with cash and loan deals only.
    public var allowsNode: Bool { self != .ppa }
}

/// Power a data node draws around the clock. Watts are the middle of each range on the spec sheet.
public enum NodeLoad: String, CaseIterable, Codable, Sendable {
    case idle, ai, allowance
    public var watts: Double { switch self { case .idle: 105; case .ai: 475; case .allowance: 700 } }
    public var name: String { switch self { case .idle: "Idle"; case .ai: "AI workload"; case .allowance: "Maximum" } }
    public var range: String {
        switch self {
        case .idle: "80 to 130 W, about 58 to 94 kWh per 30 days"
        case .ai: "400 to 550 W, about 288 to 396 kWh per 30 days"
        case .allowance: "700 W planning allowance, 504 kWh per 30 days"
        }
    }
    public var yearlyKWh: Double { watts * 8760 / 1000 }
}

/// One month of the home's usage.
public struct UsageMonth: Codable, Equatable, Sendable {
    public var label: String, kWh: Double
    public init(label: String, kWh: Double) { self.label = label; self.kWh = kWh }
    /// 0 for January to 11 for December, when the label names a month.
    var calendarIndex: Int? { Interpreter.months.firstIndex { label.hasPrefix($0) } }
}

/// Everything entered for one customer. Saved as is.
public struct Project: Codable, Equatable, Sendable {
    public var yearlyKWh = 0.0
    public var usageNote = ""
    public var months: [UsageMonth] = []
    public var pricePerKWh = 0.34
    public var offsetPercent = 100.0
    public var systemSizeOverride: Double?
    public var systemSizeBasis: Double? // yearly kWh when the size was typed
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
    public var nodes = 0
    public var nodeLoad = NodeLoad.ai
    public var nodesEnabled = true      // switched on the pricing screen, keeps the count
    public var nodePrice = 22500.0
    public var nodeIncome = 400.0       // per node, per month
    public var nodeGuarantor = ""       // company behind the guarantee
    public var nodeGuaranteeYears: Int? // nil until entered
    public var loanAPR = 9.99
    public var prepaidPPA = true        // cash and loan: takes 30% off the price
    public var subsidyCoversNode = true
    public var ppaStep: Int?            // index into Estimate.ppaCard
    public init() {}

    /// The guaranteed minimum per node. Anything entered above it is an estimate.
    public static let guaranteedNodeIncome = 400.0
    public var activeNodes: Int { nodesEnabled ? max(0, nodes) : 0 }
    public var nodeIncomeGuaranteed: Bool { nodeIncome <= Self.guaranteedNodeIncome }

    /// Quotes saved by earlier versions lack the newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Project()
        func get<T: Decodable>(_ k: CodingKeys, _ fallback: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? fallback }
        yearlyKWh = try get(.yearlyKWh, d.yearlyKWh); usageNote = try get(.usageNote, d.usageNote)
        pricePerKWh = try get(.pricePerKWh, d.pricePerKWh); offsetPercent = try get(.offsetPercent, d.offsetPercent)
        systemSizeOverride = try c.decodeIfPresent(Double.self, forKey: .systemSizeOverride)
        needsRoof = try get(.needsRoof, d.needsRoof); roofSquares = try get(.roofSquares, d.roofSquares); roofType = try get(.roofType, d.roofType)
        needsMPU = try get(.needsMPU, d.needsMPU); miscDollar = try get(.miscDollar, d.miscDollar); miscPpw = try get(.miscPpw, d.miscPpw)
        batteries = try get(.batteries, d.batteries)
        adderOverride = try c.decodeIfPresent(Double.self, forKey: .adderOverride)
        selectedPpw = try c.decodeIfPresent(Double.self, forKey: .selectedPpw)
        yearsInHome = try get(.yearsInHome, d.yearsInHome)
        nodes = try get(.nodes, d.nodes); nodeLoad = try get(.nodeLoad, d.nodeLoad)
        nodePrice = try get(.nodePrice, d.nodePrice)
        if nodes == 0 && (nodePrice == 0 || nodePrice == 20000) { nodePrice = d.nodePrice }     // earlier default prices
        nodesEnabled = try get(.nodesEnabled, true)
        prepaidPPA = try get(.prepaidPPA, false)                        // older quotes keep the price they were saved with
        subsidyCoversNode = try get(.subsidyCoversNode, true)
        systemSizeBasis = try c.decodeIfPresent(Double.self, forKey: .systemSizeBasis)
        months = try get(.months, d.months); nodeIncome = try get(.nodeIncome, d.nodeIncome)
        nodeGuarantor = try get(.nodeGuarantor, d.nodeGuarantor)
        nodeGuaranteeYears = try c.decodeIfPresent(Int.self, forKey: .nodeGuaranteeYears)
        loanAPR = try get(.loanAPR, d.loanAPR)
        ppaStep = try c.decodeIfPresent(Int.self, forKey: .ppaStep)
    }
}

public struct LoanRow: Sendable { public let years, monthlyPayment, totalSavings, averageMonthlySavings: Double }

/// Started from the website's formulas. Loan terms, the longer PPA card and data nodes are the app's own.
public struct Estimate: Sendable {
    public static let daysPerMonth = 30.417
    public static let aprRange = 6.99...12.99
    public static let loanYears = [15.0, 20.0]
    public static let mpuCost = 3500.0
    public static let subsidyRate = 0.30
    /// The first four steps are the original rate card. The rest continue its slope and need the PPA provider's confirmation.
    public static let ppaCard: [(rate: Double, ppw: Double)] = [(0.211, 6.02), (0.25, 6.83), (0.29, 7.66), (0.33, 8.49), (0.37, 9.32), (0.41, 10.15), (0.45, 10.98)]
    public static let confirmedPpaSteps = 4

    public let monthlyKWh, monthlyBill, yearlyBill, systemKw: Double
    /// Usage the system is sized for, with any data nodes.
    public let totalYearlyKWh: Double
    public let nodes: Int
    public let nodeYearlyKWh, nodeAdder, nodeMonthlyIncome, billWithNode: Double
    public let ppwRange: ClosedRange<Double>
    public let commissionPerKw: Double
    public let ppaStep: Int
    public let roofAdder, mpuAdder, batteryAdder, itemizedAdders, totalAdders: Double
    /// `price` is the full contract. `totalCost` is what the customer pays after any prepaid PPA subsidy.
    public let basePpw, ppw, price, subsidy, totalCost, commission: Double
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

    public static func loanPayment(_ amount: Double, apr: Double, years: Double) -> Double {
        let r = apr / 1200, n = years * 12
        return r == 0 ? amount / n : amount * r / (1 - pow(1 + r, -n))
    }

    /// Without a plan, the result covers the whole system, as for cash.
    public init(_ p: Project, plan: Plan = .cash) {
        nodes = plan.allowsNode ? p.activeNodes : 0
        nodeYearlyKWh = Double(nodes) * p.nodeLoad.yearlyKWh
        nodeAdder = Double(nodes) * p.nodePrice
        nodeMonthlyIncome = Double(nodes) * p.nodeIncome
        let yearly = p.yearlyKWh + nodeYearlyKWh, offset = max(0, p.offsetPercent / 100)
        totalYearlyKWh = yearly
        monthlyKWh = yearly / 12
        billWithNode = yearly * p.pricePerKWh / 12
        // Savings are measured against what the customer pays today, before any node
        yearlyBill = p.yearlyKWh * p.pricePerKWh
        monthlyBill = yearlyBill / 12
        let sizedFor = p.systemSizeBasis ?? p.yearlyKWh + Double(max(0, p.nodes)) * p.nodeLoad.yearlyKWh
        // A typed size follows the usage when nodes are added or left out
        let typed = p.systemSizeOverride.map { sizedFor > 0 ? ($0 * yearly / sizedFor * 100).rounded() / 100 : $0 }
        systemKw = typed ?? Self.suggestedSize(yearlyKWh: yearly, offsetPercent: p.offsetPercent)

        roofAdder = p.needsRoof ? p.roofSquares * p.roofType.costPerSquare : 0
        mpuAdder = p.needsMPU ? Self.mpuCost : 0
        batteryAdder = Self.batteryCost(p.batteries)
        itemizedAdders = roofAdder + mpuAdder + p.miscDollar + batteryAdder + nodeAdder
        totalAdders = p.adderOverride ?? itemizedAdders

        let watts = systemKw * 1000
        let base = systemKw > 0 ? totalAdders / watts + 2.7 + p.miscPpw : 0
        basePpw = base
        let range = 4.5...max(9, base + 2)
        ppwRange = range
        // PPA: the chosen step sets both the customer's rate and the PPW. By default, the cheapest step that covers the base.
        let card = Self.ppaCard
        ppaStep = min(card.count - 1, max(0, p.ppaStep ?? card.firstIndex { $0.ppw >= base } ?? card.count - 1))
        let match = card[ppaStep]
        let startPpw = basePpw == 0 ? range.lowerBound : basePpw
        ppw = plan == .ppa ? match.ppw : min(range.upperBound, max(range.lowerBound, p.selectedPpw ?? startPpw))
        price = ppw * watts
        let covered = p.subsidyCoversNode ? price : max(0, price - nodeAdder)
        subsidy = plan != .ppa && p.prepaidPPA ? covered * Self.subsidyRate : 0
        totalCost = price - subsidy
        commission = (ppw - basePpw) * watts
        commissionPerKw = (ppw - basePpw) * 1000

        years = max(1, p.yearsInHome)
        let n = Double(years), months = n * 12, offsetKWh = yearly * offset
        let bill = yearlyBill
        utilityTotal = (0..<years).reduce(0) { $0 + bill * pow(1.08, Double($1)) }
        utilityMonthlyFinalYear = bill * pow(1.08, n - 1) / 12

        cashPricePerKWh = offsetKWh > 0 ? (totalCost + batteryAdder * 0.5) / (offsetKWh * n) : 0
        roiYears = monthlyBill > 0 ? totalCost / (monthlyBill * 12) : 0
        // Income counts only for the guaranteed years, once they are entered
        let income = nodeMonthlyIncome * 12 * min(n, Double(p.nodeGuaranteeYears ?? years))
        cashSavings = utilityTotal - totalCost + income
        cashAverageMonthlySavings = cashSavings / months
        cashMonthlyCost = totalCost / months

        let cost = totalCost, utility = utilityTotal, apr = p.loanAPR
        loans = Self.loanYears.map { term in
            let payment = Self.loanPayment(cost, apr: apr, years: term)
            let savings = utility - payment * 12 * min(n, term) + income
            return LoanRow(years: term, monthlyPayment: payment, totalSavings: savings, averageMonthlySavings: savings / months)
        }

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

extension Project {
    /// Months from January to December in whole kWh that add up to the yearly total. Empty when the bill gave no monthly detail.
    public var calendarMonths: [(label: String, kWh: Int)] {
        guard months.count >= 2 else { return [] }
        let named = months.allSatisfy { $0.calendarIndex != nil }
        let sorted = named ? months.enumerated().sorted { ($0.element.calendarIndex!, $0.offset) < ($1.element.calendarIndex!, $1.offset) }.map(\.element) : months
        var whole = sorted.map { Int($0.kWh.rounded(.down)) }
        let spare = Int(sorted.reduce(0) { $0 + $1.kWh }.rounded()) - whole.reduce(0, +)
        let byFraction = sorted.indices.sorted { sorted[$0].kWh - sorted[$0].kWh.rounded(.down) > sorted[$1].kWh - sorted[$1].kWh.rounded(.down) }
        for i in byFraction.prefix(max(0, spare)) { whole[i] += 1 }
        return zip(sorted, whole).map { (label: $0.label, kWh: $1) }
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
