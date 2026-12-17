import SolarCore
import SwiftData
import SwiftUI

enum Plan: String, CaseIterable, Identifiable { case cash = "Cash", loan = "Loan", ppa = "PPA"; var id: Self { self } }

struct PricingView: View {
    @Bindable var session: Session
    @Environment(\.modelContext) private var store
    @State private var plan = Plan.ppa
    @State private var term = 0
    @State private var naming = false
    @State private var name = ""
    @State private var sharing: SharedPDF?
    @State private var savedCount = 0
    @AppStorage("showCommission") private var showCommission = false

    var body: some View {
        let e = Estimate(session.project)
        ScrollView {
            VStack(spacing: 16) {
                Picker("Plan", selection: $plan) { ForEach(Plan.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                PlanSummary(e: e, plan: plan, term: term)
                if plan == .loan { Picker("Loan term", selection: $term) { ForEach(e.loans.indices, id: \.self) { Text("\(e.loans[$0].years.places(1)) yr").tag($0) } }.pickerStyle(.segmented) }
                PlanDetails(e: e, plan: plan, term: term).card(0)

                VStack(spacing: 16) {
                    row("Selected PPW", "$\(e.ppw.places(3))")
                    Slider(value: Binding(get: { e.ppw }, set: { session.project.selectedPpw = $0 }), in: Estimate.ppwRange, step: 0.01) { Text("Selected PPW") }.tint(Theme.green)
                    row("Years in home", "\(e.years)")
                    Slider(value: Binding(get: { Double(session.project.yearsInHome) }, set: { session.project.yearsInHome = Int($0) }), in: 1...25, step: 1) { Text("Years in home") }.tint(Theme.green)
                }
                .card()

                VStack(spacing: 14) {
                    Toggle("Show commission", isOn: $showCommission).tint(Theme.green)
                    if showCommission { row("Commission", e.commission.money); row("Base PPW", "$\(e.basePpw.places(3))") }
                }
                .card()
                Text("Commission never appears in the PDF. Not a lending offer. Estimates only.").font(.footnote).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
            }
            .padding(20)
        }
        .background(Theme.ground).navigationTitle("Pricing")
        .toolbar { if session.project.selectedPpw != nil { Button("Reset PPW") { session.project.selectedPpw = nil } } }
        .sensoryFeedback(.success, trigger: savedCount)
        .bottomBar {
            HStack(spacing: 10) {
                Button(session.saved == nil ? "Save" : "Update") { if session.saved == nil { naming = true } else { save() } }.buttonStyle(QuietButton()).frame(width: 110)
                Button { sharing = makePDF(e) } label: { Label("Share PDF quote", systemImage: "square.and.arrow.up") }.buttonStyle(MainButton())
            }
        }
        .alert("Save this customer", isPresented: $naming) { TextField("Name", text: $name); Button("Save") { save() }; Button("Cancel", role: .cancel) {} }
        .sheet(item: $sharing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .task {
            if CommandLine.arguments.contains("pdf") { try? await Task.sleep(for: .seconds(2)); sharing = makePDF(Estimate(session.project)) }
        }
    }

    private func row(_ a: String, _ b: String) -> some View { HStack { Text(a); Spacer(); Text(b).fontWeight(.semibold).monospacedDigit() } }

    private func save() {
        if let q = session.saved { q.data = (try? JSONEncoder().encode(session.project)) ?? q.data; q.date = .now }
        else {
            let clean = name.trimmingCharacters(in: .whitespaces)
            let q = SavedQuote(name: clean.isEmpty ? "Customer" : clean, project: session.project)
            store.insert(q); session.saved = q
        }
        try? store.save()
        savedCount += 1
    }

    @MainActor private func makePDF(_ e: Estimate) -> SharedPDF? {
        let page = QuotePage(name: session.saved?.name, project: session.project, e: e, plan: plan, term: term)
        let renderer = ImageRenderer(content: page)
        let url = URL.temporaryDirectory.appending(path: "Solar quote.pdf")
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage(); ctx.closePDF()
        }
        return FileManager.default.fileExists(atPath: url.path) ? SharedPDF(url: url) : nil
    }
}

struct SharedPDF: Identifiable { let url: URL; let id = UUID() }
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context _: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}

extension Estimate {
    func monthly(_ plan: Plan, _ term: Int) -> Double { switch plan { case .cash: cashMonthlyCost; case .loan: loans[term].monthlyPayment; case .ppa: ppaMonthly } }
    func lifetimeSavings(_ plan: Plan, _ term: Int) -> Double { switch plan { case .cash: cashSavings; case .loan: loans[term].totalSavings; case .ppa: ppaTotalSavings } }
    func details(_ plan: Plan, _ term: Int) -> [(String, String)] {
        let size = [("System size", "\(systemKw.places(2)) kW")]
        let years = "Savings over \(years) year\(years == 1 ? "" : "s")"
        switch plan {
        case .cash: return size + [("Total cost", totalCost.money), ("Price per kWh", cashPricePerKWh.money), ("Pays back in", roiText), (years, cashSavings.money)]
        case .loan: return size + [("Total cost", totalCost.money), ("Loan term", "\(loans[term].years.places(1)) years"), (years, loans[term].totalSavings.money)]
        case .ppa: return size + [("Rate", "$\(ppaRate.formatted())/kWh"), ("Savings", "\(ppaSavingsPercent.places(2))%"), ("Year 5 utility bill", "\(utilityMonthlyYear5.money)/mo"), ("Year 5 PPA", "\(ppaMonthlyYear5.money)/mo"), (years, ppaTotalSavings.money)]
        }
    }
}

struct PlanSummary: View {
    let e: Estimate, plan: Plan, term: Int
    var body: some View {
        let cost = e.monthly(plan, term), diff = e.monthlyBill - cost, most = max(cost, e.monthlyBill, 1)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(abs(diff).money).font(.system(size: 54, weight: .bold)).monospacedDigit().foregroundStyle(diff >= 0 ? Theme.green : .orange).minimumScaleFactor(0.6).lineLimit(1)
                Text(diff >= 0 ? "less each month than the current bill" : "more each month than the current bill").foregroundStyle(Theme.soft)
            }
            VStack(spacing: 14) {
                bar("Current bill", e.monthlyBill, most, Color(white: 0.6))
                bar(plan == .cash ? "Cash cost over \(e.years) years" : plan == .loan ? "Loan payment" : "PPA payment", cost, most, Theme.green)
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

/// One US Letter page for the customer.
struct QuotePage: View {
    let name: String?, project: Project, e: Estimate, plan: Plan, term: Int
    var body: some View {
        let cost = e.monthly(plan, term), diff = e.monthlyBill - cost
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Solar estimate").font(.system(size: 34, weight: .bold))
                Text([name.map { "Prepared for \($0)" }, Date.now.formatted(date: .long, time: .omitted)].compactMap { $0 }.joined(separator: ", ")).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(abs(diff).money).font(.system(size: 56, weight: .bold)).foregroundStyle(diff >= 0 ? Color(red: 0.03, green: 0.45, blue: 0.2) : Color(red: 0.65, green: 0.3, blue: 0))
                Text(diff >= 0 ? "less each month than the current bill" : "more each month than the current bill")
            }
            lines([("Current bill", "\(e.monthlyBill.money)/mo"), (plan == .cash ? "Cash cost spread over \(e.years) years" : "\(plan.rawValue) payment", "\(cost.money)/mo")])
            lines([("Yearly usage", "\(Int(project.yearlyKWh.rounded()).formatted()) kWh"), ("Price per kWh", project.pricePerKWh.money3), ("Offset", "\(Int(project.offsetPercent))%")])
            lines(e.details(plan, term))
            Spacer()
            Text("Assumes the utility rate rises 8% a year\(plan == .ppa ? " and the PPA rate 3.59% a year" : ""). Not a lending offer. Estimates only. No liability for decisions.").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .font(.system(size: 14)).foregroundStyle(.black).padding(54).frame(width: 612, height: 792, alignment: .topLeading).background(.white).environment(\.colorScheme, .light)
    }
    private func lines(_ a: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(a.enumerated()), id: \.offset) { _, d in
                HStack { Text(d.0); Spacer(); Text(d.1).fontWeight(.semibold) }.padding(.vertical, 8)
                Rectangle().fill(Color(white: 0.85)).frame(height: 1)
            }
        }
    }
}
