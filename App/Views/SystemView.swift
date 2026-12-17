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
                Text("\(Int(session.project.yearlyKWh.rounded()).formatted()) kWh a year, \(Int(e.monthlyKWh.rounded()).formatted()) a month").foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 18) {
                    slider("Price per kWh", session.project.pricePerKWh.money3, $session.project.pricePerKWh, 0.10...0.80, 0.005)
                    slider("Offset", "\(Int(session.project.offsetPercent))%", Binding(get: { session.project.offsetPercent }, set: { session.project.offsetPercent = $0; session.project.systemSizeOverride = nil }), 100...200, 1)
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
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.ground).navigationTitle("Your system")
        .bottomBar { Button("See pricing") { session.path.append(.pricing) }.buttonStyle(MainButton()).disabled(e.systemKw <= 0) }
        .alert("System size (kW)", isPresented: $editingSize) {
            TextField("kW", text: $sizeText).keyboardType(.decimalPad)
            Button("Set") { if let v = Double(sizeText), v > 0 { session.project.systemSizeOverride = v } }
            Button("Use suggested") { session.project.systemSizeOverride = nil }
            Button("Cancel", role: .cancel) {}
        }
    }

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
