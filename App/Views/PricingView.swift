import SolarCore
import SwiftData
import SwiftUI

struct PricingView: View {
    @Bindable var session: Session
    @Environment(\.modelContext) private var store
    @State private var plan = Plan.ppa
    @State private var term = 1
    @State private var naming = false
    @State private var name = ""
    @State private var sharing: SharedPDF?
    @State private var savedCount = 0
    @AppStorage("showCommission") private var showCommission = false

    var body: some View {
        let e = Estimate(session.project, plan: plan)
        ScrollView {
            VStack(spacing: 16) {
                Picker("Plan", selection: $plan) { ForEach(Plan.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                PlanSummary(e: e, project: session.project, plan: plan, term: term)
                if plan != .ppa { dealCard(e) }
                if plan == .loan { loanCard(e) }
                if plan == .ppa && session.project.activeNodes > 0 { Label("The data node is left out. It is for cash and loan only.", systemImage: "info.circle").font(.subheadline).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading) }
                PlanDetails(e: e, plan: plan, term: term).card(0)

                VStack(spacing: 16) {
                    if plan == .ppa { ppaSlider(e) } else {
                        row("Selected PPW", "$\(e.ppw.places(3))")
                        Slider(value: Binding(get: { e.ppw }, set: { session.project.selectedPpw = $0 }), in: e.ppwRange) { Text("Selected PPW") }.tint(Theme.green)
                    }
                    row("Years in home", "\(e.years)")
                    Slider(value: Binding(get: { Double(session.project.yearsInHome) }, set: { session.project.yearsInHome = Int($0) }), in: 1...25, step: 1) { Text("Years in home") }.tint(Theme.green)
                }
                .card()

                VStack(spacing: 14) {
                    Toggle("Show commission", isOn: $showCommission).tint(Theme.green)
                    if showCommission {
                        row("Commission", e.commission.money)
                        row("Commission per kW", "\(e.commissionPerKw.money)/kW")
                        row("Base PPW", "$\(e.basePpw.places(3))")
                    }
                }
                .card()
                Text("Commission never appears in the PDF. Not a lending offer. Estimates only.").font(.footnote).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
            }
            .padding(20)
        }
        .defaultScrollAnchor(CommandLine.arguments.contains("quote") ? .bottom : .top)
        .background(Theme.ground).navigationTitle("Pricing")
        .toolbar { if session.project.selectedPpw != nil || session.project.ppaStep != nil { Button("Reset PPW") { session.project.selectedPpw = nil; session.project.ppaStep = nil } } }
        .sensoryFeedback(.success, trigger: savedCount)
        .bottomBar {
            HStack(spacing: 10) {
                Button(session.inBulk ? (session.queue.isEmpty ? "Save & finish" : "Save & next") : (session.saved == nil ? "Save" : "Update")) { if session.saved == nil { name = session.project.customerName; naming = true } else { save() } }.buttonStyle(QuietButton()).frame(width: session.inBulk ? 140 : 110)
                Button { sharing = makePDF(e) } label: { Label("Share PDF quote", systemImage: "square.and.arrow.up") }.buttonStyle(MainButton())
            }
        }
        .alert("Save this customer", isPresented: $naming) { TextField("Name", text: $name); Button("Save") { save() }; Button("Cancel", role: .cancel) {} }
        .sheet(item: $sharing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .task {
            if CommandLine.arguments.contains("pdf") { plan = .loan; try? await Task.sleep(for: .seconds(2)); sharing = makePDF(Estimate(session.project, plan: plan)) }
            if CommandLine.arguments.contains("loan") { plan = .loan }
        }
    }

    private func row(_ a: String, _ b: String) -> some View { HStack { Text(a); Spacer(); Text(b).fontWeight(.semibold).monospacedDigit() } }

    private func dealCard(_ e: Estimate) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(get: { e.nodes > 0 }, set: { on in
                if on && session.project.nodes == 0 { session.project.nodes = 1 }
                session.project.nodesEnabled = on
            }).animation()) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.nodes > 1 ? "\(e.nodes) data nodes" : "Data node")
                    Text("\(session.project.nodePrice.wholeMoney) each, \(session.project.nodeIncome.wholeMoney) a month income").font(.subheadline).foregroundStyle(Theme.soft)
                }
            }
            Divider().overlay(Theme.line)
            Toggle(isOn: $session.project.prepaidPPA.animation()) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.nodes > 0 ? "Prepaid PPA, 30% off solar and node" : "Prepaid PPA, 30% off")
                    Text(e.subsidy > 0 ? "Takes \(e.subsidy.money) off \(e.price.money)" : "Subsidizes the system cost").font(.subheadline).foregroundStyle(Theme.soft)
                }
            }
        }
        .tint(Theme.green).card()
    }

    private func loanCard(_ e: Estimate) -> some View {
        let low = Estimate.loanPayment(e.totalCost, apr: Estimate.aprRange.lowerBound, years: e.loans[term].years)
        let high = Estimate.loanPayment(e.totalCost, apr: Estimate.aprRange.upperBound, years: e.loans[term].years)
        return VStack(alignment: .leading, spacing: 14) {
            Picker("Loan term", selection: $term) { ForEach(e.loans.indices, id: \.self) { Text("\(Int(e.loans[$0].years)) years").tag($0) } }.pickerStyle(.segmented)
            row("Interest rate", "\(session.project.loanAPR.places(2))%")
            Slider(value: Binding(get: { session.project.loanAPR }, set: { session.project.loanAPR = ($0 * 100).rounded() / 100 }), in: Estimate.aprRange, step: 0.25) { Text("Interest rate") }.tint(Theme.green)
            Text("6.99% to 12.99% with excellent credit: \(low.money) to \(high.money) a month. Not an offer to lend.").font(.subheadline).foregroundStyle(Theme.soft)
        }
        .card()
    }

    private func ppaSlider(_ e: Estimate) -> some View {
        let last = Estimate.ppaCard.count - 1
        return VStack(alignment: .leading, spacing: 12) {
            row("PPA rate", "$\(e.ppaRate.formatted())/kWh")
            Slider(value: Binding(get: { Double(e.ppaStep) }, set: { session.project.ppaStep = Int($0.rounded()) }), in: 0...Double(last), step: 1) { Text("PPA rate") }.tint(Theme.green)
            row("PPW", "$\(e.ppaPpw.places(2))")
            if e.ppaStep >= Estimate.confirmedPpaSteps { Label("Beyond your rate card. Confirm this rate with the PPA provider.", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange) }
            if e.ppaRate > session.project.pricePerKWh { Label("Above the customer’s current \(session.project.pricePerKWh.money3)/kWh.", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange) }
        }
    }

    private func save() {
        if let q = session.saved { q.data = (try? JSONEncoder().encode(session.project)) ?? q.data; q.date = .now; q.address = session.project.serviceAddress; if q.bill == nil { q.bill = session.billPDF } }
        else {
            let clean = name.trimmingCharacters(in: .whitespaces)
            let q = SavedQuote(name: clean.isEmpty ? "Customer" : clean, project: session.project)
            q.bill = session.billPDF
            store.insert(q); session.saved = q
        }
        try? store.save()
        savedCount += 1
        // Bulk: straight on to the next bill
        if session.inBulk {
            Task { try? await Task.sleep(for: .milliseconds(600)); session.next() }
        }
    }

    @MainActor private func makePDF(_ e: Estimate) -> SharedPDF? {
        let url = URL.temporaryDirectory.appending(path: "Solar quote.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return nil }
        func add(_ page: some View) {
            ImageRenderer(content: page).render { _, draw in ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage() }
        }
        add(QuotePage(name: session.saved?.name ?? (session.project.customerName.isEmpty ? nil : session.project.customerName), project: session.project, e: e, plan: plan, term: term))
        if !session.project.calendarMonths.isEmpty { add(UsagePage(project: session.project, e: e)) }
        ctx.closePDF()
        return FileManager.default.fileExists(atPath: url.path) ? SharedPDF(url: url) : nil
    }
}

extension Project {
    var nodeIncomeWord: String { nodeIncomeGuaranteed ? "guaranteed" : "estimated" }
    var nodeIncomeNote: String {
        let amount = min(nodeIncome, Self.guaranteedNodeIncome).wholeMoney
        return "\(amount) a month per node is guaranteed for \(Self.nodeGuaranteeYears) years." + (nodeIncomeGuaranteed ? "" : " Income above that is an estimate.")
    }
}

struct SharedPDF: Identifiable { let url: URL; let id = UUID() }
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context _: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}

extension Estimate {
    /// Payment after any node income.
    func net(_ plan: Plan, _ term: Int) -> Double { monthly(plan, term) - nodeMonthlyIncome }
    func monthly(_ plan: Plan, _ term: Int) -> Double { switch plan { case .cash: cashMonthlyCost; case .loan: loans[term].monthlyPayment; case .ppa: ppaMonthly } }
    func lifetimeSavings(_ plan: Plan, _ term: Int) -> Double { switch plan { case .cash: cashSavings; case .loan: loans[term].totalSavings; case .ppa: ppaTotalSavings } }
    func details(_ plan: Plan, _ term: Int) -> [(String, String)] {
        var size = [("System size", "\(systemKw.places(2)) kW")]
        if nodes > 0 { size.append(("Data node usage", "\(Int((nodeYearlyKWh / 12).rounded()).formatted()) kWh/mo")) }
        let cost = subsidy > 0 ? [("System price", price.money), ("Prepaid PPA subsidy, 30%", "-\(subsidy.money)"), ("Cost after subsidy", totalCost.money)] : [("Total cost", totalCost.money)]
        let years = "Savings over \(years) year\(years == 1 ? "" : "s")"
        switch plan {
        case .cash: return size + cost + [("Price per kWh", cashPricePerKWh.money), ("Pays back in", roiText), (years, cashSavings.money)]
        case .loan: return size + cost + [(years, loans[term].totalSavings.money)]
        case .ppa: return size + [("Rate", "$\(ppaRate.formatted())/kWh"), ("Savings", "\(ppaSavingsPercent.places(2))%"), ("Year 5 utility bill", "\(utilityMonthlyYear5.money)/mo"), ("Year 5 PPA", "\(ppaMonthlyYear5.money)/mo"), (years, ppaTotalSavings.money)]
        }
    }
}

struct PlanSummary: View {
    let e: Estimate, project: Project, plan: Plan, term: Int
    var body: some View {
        let cost = e.monthly(plan, term), net = e.net(plan, term), diff = e.monthlyBill - net, most = max(cost, e.monthlyBill, e.nodeMonthlyIncome, 1)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(abs(diff).money).font(.system(size: 54, weight: .bold)).monospacedDigit().foregroundStyle(diff >= 0 ? Theme.green : .orange).minimumScaleFactor(0.6).lineLimit(1)
                Text(diff >= 0 ? "less each month than the current bill\(e.nodes > 0 ? ", counting \(project.nodeIncomeWord) node income" : "")" : "more each month than the current bill\(e.nodes > 0 ? ", counting \(project.nodeIncomeWord) node income" : "")").foregroundStyle(Theme.soft)
            }
            VStack(spacing: 14) {
                bar("Current bill", e.monthlyBill, most, Color(white: 0.6))
                bar(plan == .cash ? "Cash cost over \(e.years) years" : plan == .loan ? "Loan payment" : "PPA payment", cost, most, Theme.green)
                if e.nodes > 0 {
                    bar("\(project.nodeIncomeWord.capitalized) node income", e.nodeMonthlyIncome, most, Theme.sky)
                    Divider().overlay(Theme.line)
                    HStack { Text(net >= 0 ? "Left to pay" : "Left over").fontWeight(.semibold); Spacer(); Text("\(abs(net).money)/mo").fontWeight(.bold).monospacedDigit() }
                    Text(project.nodeIncomeNote).font(.subheadline).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .card()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func bar(_ name: String, _ v: Double, _ most: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(name); Spacer(); Text(v.money).fontWeight(.semibold).monospacedDigit() }
            GeometryReader { g in RoundedRectangle(cornerRadius: 6).fill(color).frame(width: max(4, g.size.width * v / most)) }.frame(height: 18).accessibilityHidden(true)
        }
    }
}

struct PlanDetails: View {
    let e: Estimate, plan: Plan, term: Int
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(e.details(plan, term).enumerated()), id: \.offset) { i, d in
                if i > 0 { Divider().overlay(Theme.line) }
                HStack { Text(d.0).foregroundStyle(Theme.soft); Spacer(); Text(d.1).fontWeight(.semibold).monospacedDigit() }.padding(.horizontal, 16).frame(minHeight: 48)
            }
        }
    }
}

/// Second page: the home's usage for each month, January to December.
struct UsagePage: View {
    let project: Project, e: Estimate
    var body: some View {
        let months = project.calendarMonths, most = Double(max(1, months.map(\.kWh).max() ?? 1)), total = months.reduce(0) { $0 + $1.kWh }
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Electric usage by month").font(.system(size: 28, weight: .bold))
                Text("Read from the usage graph on the electric bill").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(months.enumerated()), id: \.offset) { _, m in
                    HStack(spacing: 14) {
                        Text(m.label).frame(width: 78, alignment: .leading)
                        Rectangle().fill(Color(red: 0.12, green: 0.45, blue: 0.7)).frame(width: max(2, 290 * Double(m.kWh) / most), height: 16)
                        Spacer(minLength: 0)
                        Text("\(m.kWh.formatted()) kWh").fontWeight(.semibold).monospacedDigit().fixedSize()
                    }
                    .frame(height: 35)
                    Rectangle().fill(Color(white: 0.85)).frame(height: 1)
                }
                HStack { Text(months.count == 12 ? "Year" : "Total of \(months.count) months"); Spacer(); Text("\(total.formatted()) kWh") }.font(.system(size: 16, weight: .bold)).frame(height: 42)
                HStack { Text("Average month"); Spacer(); Text("\(Int((Double(total) / Double(months.count)).rounded()).formatted()) kWh").fontWeight(.semibold) }
                if e.nodes > 0 { HStack { Text("Data node, added each month"); Spacer(); Text("+\(Int((e.nodeYearlyKWh / 12).rounded()).formatted()) kWh").fontWeight(.semibold) }.padding(.top, 10) }
            }
            Spacer()
            Text("Months are read from a graph, so small differences from the bill are normal.").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .font(.system(size: 14)).foregroundStyle(.black).padding(54).frame(width: 612, height: 792, alignment: .topLeading).background(.white).environment(\.colorScheme, .light)
    }
}

/// First page for the customer, US Letter.
struct QuotePage: View {
    let name: String?, project: Project, e: Estimate, plan: Plan, term: Int
    var body: some View {
        let cost = e.monthly(plan, term), net = e.net(plan, term), diff = e.monthlyBill - net
        let node = e.nodes == 0 ? [] : [("\(project.nodeIncomeWord.capitalized) data node income", "\(e.nodeMonthlyIncome.money)/mo"), (net >= 0 ? "Left to pay" : "Left over", "\(abs(net).money)/mo")]
        let rate = plan == .loan ? [("Loan", "\(Int(e.loans[term].years)) years at \(project.loanAPR.places(2))%")] : []
        VStack(alignment: .leading, spacing: e.nodes > 0 ? 18 : 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Solar estimate").font(.system(size: 34, weight: .bold))
                Text([name.map { "Prepared for \($0)" }, Date.now.formatted(date: .long, time: .omitted)].compactMap { $0 }.joined(separator: ", ")).foregroundStyle(.secondary)
                if !project.serviceAddress.isEmpty { Text(project.serviceAddress).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(abs(diff).money).font(.system(size: 56, weight: .bold)).foregroundStyle(diff >= 0 ? Color(red: 0.03, green: 0.45, blue: 0.2) : Color(red: 0.65, green: 0.3, blue: 0))
                Text(diff >= 0 ? "less each month than the current bill\(e.nodes > 0 ? ", counting \(project.nodeIncomeWord) node income" : "")" : "more each month than the current bill\(e.nodes > 0 ? ", counting \(project.nodeIncomeWord) node income" : "")")
            }
            lines([("Current bill", "\(e.monthlyBill.money)/mo"), (plan == .cash ? "Cash cost spread over \(e.years) years" : "\(plan.rawValue) payment", "\(cost.money)/mo")] + node)
            lines([("Yearly usage", "\(Int(project.yearlyKWh.rounded()).formatted()) kWh"), ("Price per kWh", project.pricePerKWh.money3), ("Offset", "\(Int(project.offsetPercent))%")])
            lines(e.details(plan, term) + rate)
            Spacer()
            Text("Assumes the utility rate rises 8% a year\(plan == .ppa ? " and the PPA rate 3.59% a year" : "").\(plan == .loan ? " Loan rates run from 6.99% to 12.99% with excellent credit and depend on lender approval." : "")\(e.subsidy > 0 ? " The 30% subsidy requires approval and a signed prepaid PPA." : "")\(e.nodes > 0 ? " \(project.nodeIncomeNote) Node power use is an estimate and changes with workload." : "") Not a lending offer. Estimates only. No liability for decisions.").font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 14)).foregroundStyle(.black).padding(54).frame(width: 612, height: 792, alignment: .topLeading).background(.white).environment(\.colorScheme, .light)
    }
    private func lines(_ a: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(a.enumerated()), id: \.offset) { _, d in
                HStack { Text(d.0); Spacer(); Text(d.1).fontWeight(.semibold) }.padding(.vertical, 5)
                Rectangle().fill(Color(white: 0.85)).frame(height: 1)
            }
        }
    }
}
