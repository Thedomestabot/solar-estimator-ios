import SolarCore
import SwiftUI

struct SystemView: View {
    @Bindable var session: Session
    @State private var editingSize = false
    @State private var sizeText = ""
    @State private var showMore = false

    var body: some View {
        let e = Estimate(session.project)
        ScrollView {
            VStack(spacing: 16) {
                HStack(alignment: .bottom) {
                    Button { sizeText = e.systemKw.places(2); editingSize = true } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(e.systemKw.places(2)).font(.system(size: 60, weight: .bold)).monospacedDigit().contentTransition(.numericText()).minimumScaleFactor(0.6).lineLimit(1)
                            Text("kW").font(.title2)
                            Image(systemName: "pencil").font(.headline).foregroundStyle(Theme.sky)
                        }
                        .foregroundStyle(.white)
                    }
                    .accessibilityLabel("System size \(e.systemKw.places(2)) kilowatts. Edit.")
                    Spacer()
                    VStack(alignment: .trailing) { Text("Current bill").font(.subheadline).foregroundStyle(Theme.soft); Text("\(e.monthlyBill.money)/mo").font(.title3.bold()).monospacedDigit() }
                }
                Text("\(Int(e.totalYearlyKWh.rounded()).formatted()) kWh a year, \(Int(e.monthlyKWh.rounded()).formatted()) a month\(e.nodes > 0 ? ", with the data node\(e.nodes == 1 ? "" : "s")" : "")").foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 18) {
                    slider("Price per kWh", session.project.pricePerKWh.money3, $session.project.pricePerKWh, 0.10...0.80, 0.005)
                    slider("Offset", "\(Int(session.project.offsetPercent))%", Binding(get: { session.project.offsetPercent }, set: { session.project.offsetPercent = $0; session.project.systemSizeOverride = nil; session.project.systemSizeBasis = nil }), 100...200, 1)
                }
                .card()

                VStack(spacing: 14) {
                    Toggle("New roof", isOn: $session.project.needsRoof.animation())
                    if session.project.needsRoof {
                        Picker("Roof type", selection: $session.project.roofType) { Text("Comp shingle").tag(RoofType.comp); Text("Tile").tag(RoofType.tile) }.pickerStyle(.segmented)
                        Stepper("\(Int(session.project.roofSquares)) squares, \(e.roofAdder.wholeMoney)", value: $session.project.roofSquares, in: 1...200)
                    }
                    Divider().overlay(Theme.line)
                    Toggle("MPU, \(Estimate.mpuCost.wholeMoney)", isOn: $session.project.needsMPU)
                    Divider().overlay(Theme.line)
                    Stepper(session.project.batteries == 0 ? "No batteries" : "\(session.project.batteries) batter\(session.project.batteries == 1 ? "y" : "ies"), \(e.batteryAdder.wholeMoney)", value: $session.project.batteries, in: 0...12)
                }
                .tint(Theme.green).card()

                nodeCard(e)

                DisclosureGroup("Other adders", isExpanded: $showMore) {
                    VStack(spacing: 14) {
                        amount("Dollar adder", $session.project.miscDollar)
                        amount("PPW adder ($/W)", $session.project.miscPpw)
                        HStack {
                            Text("Override total"); Spacer()
                            TextField("None", value: $session.project.adderOverride, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 120)
                        }
                    }
                    .padding(.top, 14)
                }
                .tint(.white).card()
                HStack { Text("Total adders").foregroundStyle(Theme.soft); Spacer(); Text(e.totalAdders.money).fontWeight(.semibold).monospacedDigit() }.padding(.horizontal, 4)
            }
            .padding(20).animation(.snappy, value: e.systemKw)
        }
        .defaultScrollAnchor(CommandLine.arguments.contains("node") ? .bottom : .top)
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.ground).navigationTitle("Your system")
        .bottomBar { Button("See pricing") { session.path.append(.pricing) }.buttonStyle(MainButton()).disabled(e.systemKw <= 0) }
        .alert("System size (kW)", isPresented: $editingSize) {
            TextField("kW", text: $sizeText).keyboardType(.decimalPad)
            Button("Set") { if let v = Double(sizeText), v > 0 { session.project.systemSizeOverride = v; session.project.systemSizeBasis = Estimate(session.project).totalYearlyKWh } }
            Button("Use suggested") { session.project.systemSizeOverride = nil; session.project.systemSizeBasis = nil }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func nodeCard(_ e: Estimate) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Stepper(value: Binding(get: { e.nodes }, set: { session.project.nodes = $0; session.project.nodesEnabled = true }).animation(), in: 0...4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.nodes == 0 ? "No data node" : "\(e.nodes) data node\(e.nodes == 1 ? "" : "s")")
                    Text("Cash and loan only").font(.subheadline).foregroundStyle(Theme.soft)
                }
            }
            if e.nodes > 0 {
                Picker("Node load", selection: $session.project.nodeLoad) { ForEach(NodeLoad.allCases, id: \.self) { Text($0.name).tag($0) } }.pickerStyle(.segmented)
                Text("\(session.project.nodeLoad.range). Uses the middle, running nonstop.").font(.subheadline).foregroundStyle(Theme.soft)
                Divider().overlay(Theme.line)
                amount("Price each", $session.project.nodePrice)
                amount("Monthly income each", $session.project.nodeIncome)
                Text(session.project.nodeIncomeGuaranteed ? "Guaranteed minimum of $400 a month per node." : "$400 is guaranteed. Anything above it is shown as an estimate.").font(.subheadline).foregroundStyle(Theme.soft)
                HStack { Text("Guaranteed by"); TextField("Company name", text: $session.project.nodeGuarantor).multilineTextAlignment(.trailing) }
                HStack {
                    Text("Guaranteed for"); Spacer()
                    Picker("Guaranteed for", selection: $session.project.nodeGuaranteeYears) {
                        Text("Not entered").tag(Int?.none)
                        ForEach(1...25, id: \.self) { Text("\($0) year\($0 == 1 ? "" : "s")").tag(Int?.some($0)) }
                    }
                    .labelsHidden()
                }
                if session.project.nodeGuaranteeYears == nil { Label("Enter the length. Until then, long-term savings count the income for every year.", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange) }
                Divider().overlay(Theme.line)
                line("Node usage", "+\(Int((e.nodeYearlyKWh / 12).rounded()).formatted()) kWh/mo")
                line("Bill today", e.monthlyBill.money)
                line("Bill with node, no solar", e.billWithNode.money)
                DisclosureGroup("Power and circuit") {
                    Text("At 120 V, an AI workload draws about 3.5 to 4.8 A and the 700 W allowance about 6.2 A. Check the actual circuit load. The 700 W figure is a planning allowance: 300 W GPU, 230 W CPU and 70 W for the rest, at 90% power supply efficiency. The 1,000 W power supply rating is its capacity, not expected use.")
                        .font(.subheadline).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }
                .tint(.white)
                if session.project.nodePrice == 0 { Label("Enter what you charge for a node. It is $0 in this quote.", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange) }
            }
        }
        .card()
    }
    private func line(_ a: String, _ b: String) -> some View { HStack { Text(a); Spacer(); Text(b).fontWeight(.semibold).monospacedDigit() } }

    private func slider(_ name: String, _ value: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double) -> some View {
        VStack(spacing: 6) {
            HStack { Text(name); Spacer(); Text(value).fontWeight(.semibold).monospacedDigit() }
            Slider(value: v, in: range, step: step) { Text(name) }.tint(Theme.green)
        }
    }
    private func amount(_ name: String, _ v: Binding<Double>) -> some View {
        HStack { Text(name); Spacer(); TextField("0", value: v, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 120) }
    }
}

extension Double { var money3: String { formatted(.currency(code: "USD").precision(.fractionLength(2...3))) } }
