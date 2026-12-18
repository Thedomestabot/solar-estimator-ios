import SolarCore
import SwiftUI

/// Shows the original graph with the reading drawn on it. Any bar can be dragged, retyped or left out.
struct CheckView: View {
    @Bindable var session: Session
    @State private var selected: Int?
    @State private var dragStart: Double?
    @State private var topText = ""
    @State private var tick = 0
    @State private var useBillRate = true
    @State private var typedCharges: Double?
    @State private var typedKWh: Double?
    @FocusState private var editing: Int?

    private var reading: Binding<BillReading>? { session.reading.map { r in Binding(get: { session.reading ?? r }, set: { session.reading = $0 }) } }

    var body: some View {
        ScrollView {
            if let r = reading {
                VStack(alignment: .leading, spacing: 16) {
                    message(r.wrappedValue)
                    if r.wrappedValue.monthsUnread { Label("The months weren’t readable. Type one, like Nov, and the rest fill in.", systemImage: "calendar").foregroundStyle(.orange) }
                    if let rate = r.wrappedValue.billRate { rateCard(rate) } else { typeRateCard(r) }
                    graph(r)
                    scale(r)
                    list(r)
                }
                .padding(20)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.ground).navigationTitle("Check the numbers")
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } } }
        .sensoryFeedback(.selection, trigger: tick)
        .bottomBar {
            let yearly = session.reading?.yearlyKWh
            VStack(spacing: 10) {
                HStack { Text("Yearly usage").foregroundStyle(Theme.soft); Spacer(); Text(yearly.map { "\(Int($0.rounded()).formatted()) kWh" } ?? "Needs a scale").font(.title3.bold()).monospacedDigit() }
                Button("Calculate") {
                    guard let yearly, let r = session.reading else { return }
                    session.project.yearlyKWh = yearly
                    session.project.systemSizeOverride = nil; session.project.systemSizeBasis = nil
                    session.project.months = r.usageMonths
                    if useBillRate, let rate = r.billRate { session.project.pricePerKWh = rate.rate }
                    session.project.usageNote = r.included.compactMap { m in r.value(m).map { "\(m.label): \($0.places(2))" } }.joined(separator: ", ")
                    session.path.append(.system)
                }
                .buttonStyle(MainButton()).disabled(yearly == nil)
            }
        }
        .onAppear { topText = session.reading?.axis.v1.map { $0.places(2) } ?? "" }
    }

    private func typeRateCard(_ r: Binding<BillReading>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cost per kWh wasn’t found").font(.headline)
            Text("Open the whole bill PDF, or scan or pick every page. Or type them from page one:").font(.subheadline).foregroundStyle(Theme.soft)
            HStack { Text("New charges"); Spacer(); TextField("$0.00", value: $typedCharges, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 130) }
            HStack { Text("kWh used"); Spacer(); TextField("0", value: $typedKWh, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 130) }
            Text("Leave out any past due balance.").font(.subheadline).foregroundStyle(Theme.soft)
        }
        .card()
        .onChange(of: typedCharges) { _, _ in useTyped(r) }
        .onChange(of: typedKWh) { _, _ in useTyped(r) }
    }

    private func useTyped(_ r: Binding<BillReading>) {
        guard let c = typedCharges, let k = typedKWh, c > 0, k > 0 else { return }
        r.wrappedValue.billRate = BillRate(charges: c, kWh: k, chargesFrom: "what you typed", kWhFrom: "what you typed")
    }

    private func rateCard(_ b: BillRate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Cost per kWh from this bill").font(.headline); Spacer()
                Text("$\(b.rate.places(3))").font(.title2.bold()).monospacedDigit()
            }
            Text("\(b.charges.money) new charges ÷ \(Int(b.kWh.rounded()).formatted()) kWh").monospacedDigit()
            Text("Charges from \(b.chargesFrom). Usage from \(b.kWhFrom). Past due amounts are never counted.").font(.subheadline).foregroundStyle(Theme.soft)
            Toggle("Use for this quote", isOn: $useBillRate).tint(Theme.green)
        }
        .card()
    }

    private func message(_ r: BillReading) -> some View {
        let text = switch r.concern {
        case .none: r.included.count == r.months.count ? "Read \(r.months.count) bars. Compare them with the graph." : "Read \(r.months.count) bars, using \(r.included.count)."
        case .noScale: r.axis.v1 == nil ? "Bars found. Type the number at the top of the scale to finish." : "Read \(r.months.count) bars. Compare them with the graph."
        case .oneScaleNumber: "Only one scale number was readable. Check the top of the scale."
        case .scaleConflict: "The scale doesn’t match a total printed on the bill. Check the top of the scale."
        case .fewBars: "Read \(r.months.count) bars. The year is worked out from their average."
        }
        let calm = r.concern == .none || (r.concern == .noScale && r.axis.v1 != nil)
        return Label(text, systemImage: calm ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(calm ? Theme.green : .orange)
    }

    private func graph(_ r: Binding<BillReading>) -> some View {
        let topY = r.wrappedValue.axis.capped && r.wrappedValue.axis.v1 != nil ? r.wrappedValue.axis.y1 : 0
        let size = CGSize(width: r.wrappedValue.picture.width, height: r.wrappedValue.picture.height)
        return VStack(alignment: .leading, spacing: 10) {
            GeometryReader { g in
                let k = g.size.width / size.width
                ZStack(alignment: .topLeading) {
                    Image(decorative: r.wrappedValue.picture, scale: 1).resizable()
                    ForEach(Array(r.wrappedValue.months.enumerated()), id: \.element.id) { i, m in
                        let on = selected == i
                        if on { Rectangle().fill(Theme.sky.opacity(0.3)).frame(width: m.width * k + 4, height: max(0, (r.wrappedValue.axis.y0 - m.y) * k)).offset(x: (m.x - m.width / 2) * k - 2, y: m.y * k) }
                        Capsule().fill(!m.included ? Color.gray : on ? Color.blue : Color.red).frame(width: max(6, m.width * k), height: 4).offset(x: (m.x - m.width / 2) * k, y: m.y * k - 2)
                    }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let x = v.startLocation.x / k
                    if dragStart == nil {
                        guard let i = r.wrappedValue.months.indices.min(by: { abs(r.wrappedValue.months[$0].x - x) < abs(r.wrappedValue.months[$1].x - x) }) else { return }
                        selected = i; dragStart = r.wrappedValue.months[i].y; tick += 1
                    }
                    guard let i = selected, let start = dragStart, abs(v.translation.height) > 3 else { return }
                    // Moves slower than the finger, for precision
                    r.wrappedValue.months[i].y = min(r.wrappedValue.axis.y0, max(topY, start + v.translation.height / k * 0.35))
                    r.wrappedValue.months[i].exact = nil
                }.onEnded { _ in dragStart = nil })
            }
            .aspectRatio(size.width / size.height, contentMode: .fit).clipShape(.rect(cornerRadius: 12))
            .accessibilityElement().accessibilityLabel("The scanned graph. Values are listed below.")
            if let i = selected, r.wrappedValue.months.indices.contains(i) {
                let m = r.wrappedValue.months[i]
                HStack(alignment: .firstTextBaseline) {
                    MonthField(label: m.label) { r.wrappedValue.nameMonth(at: i, $0) }.frame(maxWidth: 150)
                    Spacer()
                    Text(r.wrappedValue.value(m)?.places(2) ?? "–").font(.title2.bold()).monospacedDigit().contentTransition(.numericText())
                    Text(r.wrappedValue.unit == .daily ? "kWh/day" : "kWh").foregroundStyle(Theme.soft)
                }
            } else { Text("Touch a bar and drag up or down to adjust it.").font(.subheadline).foregroundStyle(Theme.soft) }
        }
        .card(14)
    }

    private func scale(_ r: Binding<BillReading>) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text("Top of scale"); Spacer()
                TextField("41", text: $topText).keyboardType(.decimalPad).multilineTextAlignment(.trailing).font(.headline).frame(width: 110).focused($editing, equals: -1)
                    .onChange(of: topText) { _, t in
                        guard editing == -1 else { return }
                        let v = Double(t.replacingOccurrences(of: ",", with: ""))
                        r.wrappedValue.axis.v1 = (v ?? 0) > 0 ? v : nil
                        for i in r.wrappedValue.months.indices { r.wrappedValue.months[i].exact = nil }
                    }
            }
            Picker("Bars show", selection: r.unit) { Text("kWh per day").tag(UsageUnit.daily); Text("kWh per month").tag(UsageUnit.monthly) }.pickerStyle(.segmented)
        }
        .card()
    }

    private func list(_ r: Binding<BillReading>) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(r.wrappedValue.months.enumerated()), id: \.element.id) { i, m in
                if i > 0 { Divider().overlay(Theme.line) }
                HStack(spacing: 12) {
                    Button { r.wrappedValue.months[i].included.toggle(); tick += 1 } label: {
                        Image(systemName: m.included ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(m.included ? Theme.green : Theme.soft).frame(width: 32, height: 48)
                    }
                    .accessibilityLabel(m.included ? "Leave out \(m.label)" : "Include \(m.label)")
                    MonthField(label: m.label, dim: !m.included) { r.wrappedValue.nameMonth(at: i, $0) }
                    Spacer()
                    TextField("0", value: Binding(get: { (r.wrappedValue.value(m) ?? 0).rounded(to: 2) }, set: { v in
                        if abs(v - (r.wrappedValue.value(m) ?? 0)) > 0.005 { r.wrappedValue.months[i].exact = max(0, v) }
                    }), format: .number.precision(.fractionLength(2)))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).fontWeight(.semibold).monospacedDigit().frame(width: 100, height: 48).focused($editing, equals: i)
                }
                .padding(.horizontal, 14).background(selected == i ? Theme.sky.opacity(0.14) : .clear)
            }
        }
        .background(Theme.card, in: .rect(cornerRadius: 20)).clipShape(.rect(cornerRadius: 20))
    }
}

/// A bar's month. Accepts "nov", "Nov 24" or "11/24" when editing ends.
struct MonthField: View {
    let label: String
    var dim = false
    let commit: (String) -> Bool
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 5) {
            TextField("Month", text: $text).focused($focused).submitLabel(.done).autocorrectionDisabled().textInputAutocapitalization(.words)
                .strikethrough(dim && !focused).foregroundStyle(dim ? Theme.soft : .white).frame(minHeight: 44).fixedSize(horizontal: true, vertical: false)
            Image(systemName: "pencil").font(.caption).foregroundStyle(Theme.sky).accessibilityHidden(true)
        }
        .contentShape(.rect).onTapGesture { focused = true }
        .accessibilityLabel("Month for \(label)")
        .onAppear { text = label }
        .onChange(of: label) { _, new in if !focused { text = new } }
        .onChange(of: focused) { _, now in
            if now { if label.hasPrefix("Bar ") { text = "" } }
            else { if text != label, !text.isEmpty { _ = commit(text) } ; Task { @MainActor in text = label } }
        }
    }
}

extension Double { func rounded(to n: Int) -> Double { let p = pow(10, Double(n)); return (self * p).rounded() / p } }
