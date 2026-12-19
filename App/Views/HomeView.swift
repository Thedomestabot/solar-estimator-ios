import PDFKit
import PhotosUI
import SolarCore
import SwiftData
import SwiftUI
import VisionKit

enum Screen: Hashable { case check, system, pricing }

/// The estimate being worked on.
@MainActor @Observable final class Session {
    var reading: BillReading?
    var project = Project()
    var saved: SavedQuote?
    var billPDF: Data?
    var path: [Screen] = []

    func start(_ r: BillReading, bill: Data?) {
        reading = r; project = Project(); saved = nil; billPDF = bill
        project.customerName = r.info.name; project.serviceAddress = r.info.address
        path = [.check]
    }
    func start(yearly: Double, note: String) {
        reading = nil; saved = nil; billPDF = nil
        project = Project(); project.yearlyKWh = yearly; project.usageNote = note
        path = [.system]
    }
    // Bulk: bills waiting their turn, worked one after another
    struct QueuedBill { var name: String; var data: Data; var reading: BillReading? = nil; var pdf: Data? = nil }
    /// Bills picked for a bulk run but not started yet; kept while you go folder to folder.
    var staged: [StagedBill] = []
    var showingBulk = false
    var lastFolder: URL? = UserDefaults.standard.url(forKey: "bulkFolder") {
        didSet { UserDefaults.standard.set(lastFolder, forKey: "bulkFolder") }
    }
    var queue: [QueuedBill] = []
    var bulkTotal = 0
    var bulkSkipped: [String] = []
    var currentFile: String?
    var loading = false
    var bulkMessage: String?
    /// Which bill of the bulk set is open now (1-based).
    var bulkPosition: Int { bulkTotal - queue.count }
    var inBulk: Bool { bulkTotal > 0 }

    func startBulk(_ bills: [QueuedBill]) {
        queue = bills; bulkTotal = bills.count; bulkSkipped = []; bulkMessage = nil
        next()
    }
    func stopBulk() { queue = []; bulkTotal = 0; currentFile = nil }

    /// Opens the next bill in the bulk set; bills that can't be read are skipped and listed at the end.
    func next() {
        guard !queue.isEmpty else {
            if inBulk {
                let done = bulkTotal - bulkSkipped.count
                bulkMessage = "All done: \(done) of \(bulkTotal) bills." + (bulkSkipped.isEmpty ? "" : " Couldn’t read: \(bulkSkipped.joined(separator: ", ")).")
                stopBulk(); path = []
            }
            return
        }
        let bill = queue.removeFirst()
        currentFile = bill.name
        if let r = bill.reading { start(r, bill: bill.pdf); return }
        loading = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try Session.read(bill.data) } }.value
            loading = false
            switch result {
            case .success(let (r, pdf)): start(r, bill: pdf)
            case .failure: bulkSkipped.append(bill.name); next()
            }
        }
    }

    /// Reads a bill file: a PDF or a picture.
    nonisolated static func read(_ data: Data) throws -> (BillReading, Data?) {
        if data.prefix(1024).range(of: Data("%PDF".utf8)) != nil { return (try BillReader.read(pdfData: data), data) }
        guard let image = UIImage(data: data) else { throw BillReaderError.unreadable }
        return (try BillReader.read(images: [image.upright()]), [image].pdfData)
    }

    func open(_ q: SavedQuote) {
        guard let p = q.project else { return }
        reading = nil; saved = q; project = p; billPDF = q.bill; path = [.system, .pricing]
    }
}

struct HomeView: View {
    @State private var session = Session()
    @Query(sort: \SavedQuote.date, order: .reverse) private var quotes: [SavedQuote]
    @Environment(\.modelContext) private var store
    @State private var scanning = false
    @State private var choosingFile = false
    @State private var typing = false
    @State private var busy = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var problem: String?
    @State private var settings = false

    var body: some View {
        NavigationStack(path: $session.path) {
            List {
                Section {
                    VStack(spacing: 16) {
                        Image(systemName: "doc.viewfinder").font(.system(size: 54, weight: .light)).foregroundStyle(Theme.green).padding(.top, 10).accessibilityHidden(true)
                        Text("Scan the usage graph on an electric bill").font(.title2.bold()).multilineTextAlignment(.center)
                        Button { scanning = true } label: { Label("Scan bill", systemImage: "camera.fill") }
                            .buttonStyle(MainButton()).disabled(!VNDocumentCameraViewController.isSupported)
                        HStack(spacing: 10) {
                            PhotosPicker(selection: $photos, maxSelectionCount: 8, matching: .images) { Text("Photos") }.buttonStyle(QuietButton())
                            Button("Files") { choosingFile = true }.buttonStyle(QuietButton())
                            Button("Type usage") { typing = true }.buttonStyle(QuietButton())
                        }
                        Button { session.showingBulk = true } label: {
                            Label(session.staged.isEmpty ? "Bulk bills" : "Bulk bills (\(session.staged.count) picked)", systemImage: "square.stack.3d.up")
                        }.buttonStyle(QuietButton())
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(Theme.card)
                }
                Section("Saved customers") {
                    if quotes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Quotes you save appear here.").foregroundStyle(Theme.soft)
                            Button("Try a sample graph") { read { try BillReader.read(SampleBill.image()) } }
                        }
                        .listRowBackground(Theme.card)
                    }
                    ForEach(quotes) { q in
                        Button { session.open(q) } label: { row(q) }.listRowBackground(Theme.card)
                    }
                    .onDelete { $0.map { quotes[$0] }.forEach(store.delete) }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.ground)
            .navigationTitle("Solar Estimator")
            .toolbar { Button { settings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings") }
            .navigationDestination(for: Screen.self) { s in
                Group {
                    switch s {
                    case .check: CheckView(session: session)
                    case .system: SystemView(session: session)
                    case .pricing: PricingView(session: session)
                    }
                }
                .safeAreaInset(edge: .top) { if session.inBulk { BulkBar(session: session) } }
            }
        }
        .overlay {
            if busy || session.loading {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text(session.loading && session.inBulk ? "Opening bill \(session.bulkPosition) of \(session.bulkTotal)" : "Reading the graph").font(.headline)
                }
                    .padding(28).background(.ultraThinMaterial, in: .rect(cornerRadius: 22))
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentCamera { pages in
                scanning = false
                if !pages.isEmpty { read(bill: pages.pdfData) { try BillReader.read(images: pages.map { try $0.upright() }) } }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            if urls.count == 1 { open(urls[0]); return }
            // Several bills: collect them first, so more can be added from other folders
            session.addToBulk(urls, saved: quotes)
            session.showingBulk = true
        }
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task {
                var images: [UIImage] = []
                for item in items { if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { images.append(image) } }
                guard !images.isEmpty else { problem = "Those photos could not be opened."; return }
                read(bill: images.pdfData) { try BillReader.read(images: images.map { try $0.upright() }) }
            }
        }
        .onOpenURL(perform: open)
        .sheet(isPresented: $settings) { SettingsView() }
        .sheet(isPresented: $session.showingBulk) { BulkView(session: session, saved: quotes) }
        .sheet(isPresented: $typing) { TypeUsageView { session.start(yearly: $0.yearlyKWh, note: $0.note) } }
        .alert("Bulk bills", isPresented: .init(get: { session.bulkMessage != nil }, set: { if !$0 { session.bulkMessage = nil } })) { Button("OK") {} } message: { Text(session.bulkMessage ?? "") }
        .alert("Could not read the bill", isPresented: .init(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
        .task { await demo() }
    }

    private func row(_ q: SavedQuote) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(q.name).font(.headline).foregroundStyle(.white)
                Text([q.address ?? "", q.date.formatted(date: .abbreviated, time: .omitted)].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.soft).lineLimit(1)
            }
            Spacer()
            if let p = q.project { Text("\(Estimate(p).systemKw.places(2)) kW").foregroundStyle(Theme.soft).monospacedDigit() }
        }
    }

    private func open(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let data else { problem = "That file could not be opened."; return }
        let isPDF = data.prefix(1024).range(of: Data("%PDF".utf8)) != nil
        read(bill: isPDF ? data : UIImage(data: data).map { [$0].pdfData }) {
            if data.prefix(1024).range(of: Data("%PDF".utf8)) != nil { return try BillReader.read(pdfData: data) }
            guard let image = UIImage(data: data) else { throw BillReaderError.unreadable }
            return try BillReader.read(images: [image.upright()])
        }
    }

    private func read(bill: Data? = nil, _ work: @escaping @Sendable () throws -> BillReading) {
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try work() } }.value
            busy = false
            switch result {
            case .success(let r): session.start(r, bill: bill)
            case .failure(let e): problem = e.localizedDescription
            }
        }
    }

    /// Used only to take screenshots of each screen during builds.
    private func demo() async {
        guard let i = CommandLine.arguments.firstIndex(of: "-demo"), CommandLine.arguments.count > i + 1 else { return }
        let name = CommandLine.arguments[i + 1]
        guard name != "home", let r = try? await Task.detached(operation: { try BillReader.read(SampleBill.image()) }).value else { return }
        var shown = r
        if name == "months" { for i in shown.months.indices { shown.months[i].label = "Bar \(i + 1)" } }
        shown.info = BillInfo(name: "Jane Sample", address: "100 Main St, Anytown, CA 90000")
        session.start(shown, bill: nil)
        session.project.roof = name == "system" ? RoofInsight(maxArrayAreaMeters2: 78.5, maxPanelsGoogle: 40, maxSunshineHoursPerYear: 1900, sunshineQuantiles: [300, 700, 900, 1100, 1300, 1500, 1650, 1750, 1800, 1850, 1900], roofAreaMeters2: 160, imageryQuality: "HIGH", latitude: 34.0522, longitude: -118.2437) : nil
        if name == "check" || name == "months" { return }
        session.project.yearlyKWh = r.yearlyKWh ?? 0
        session.project.months = r.usageMonths
        if name == "node" || name == "loan" || name == "pdf" { session.project.nodes = 1 }
        session.path = name == "system" || name == "node" ? [.check, .system] : [.check, .system, .pricing]
    }
}


extension UIImage {
    /// Pixels with the photo's rotation applied.
    func upright() throws -> CGImage {
        let side = max(size.width, size.height), s = min(1, 2400 / max(1, side * scale)) * scale
        let target = CGSize(width: size.width * s, height: size.height * s)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(size: target, format: format).image { c in
            UIColor.white.setFill(); c.fill(CGRect(origin: .zero, size: target))
            draw(in: CGRect(origin: .zero, size: target))
        }
        guard let cg = image.cgImage else { throw BillReaderError.unreadable }
        return cg
    }
}

/// Apple's document camera: finds the page, captures by itself and straightens it.
struct DocumentCamera: UIViewControllerRepresentable {
    let done: ([UIImage]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let c = VNDocumentCameraViewController(); c.delegate = context.coordinator; return c
    }
    func updateUIViewController(_: VNDocumentCameraViewController, context _: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: ([UIImage]) -> Void
        init(_ done: @escaping ([UIImage]) -> Void) { self.done = done }
        func documentCameraViewController(_: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) { done((0..<scan.pageCount).map(scan.imageOfPage)) }
        func documentCameraViewControllerDidCancel(_: VNDocumentCameraViewController) { done([]) }
        func documentCameraViewController(_: VNDocumentCameraViewController, didFailWithError _: Error) { done([]) }
    }
}

struct TypeUsageView: View {
    let use: (ParsedUsage) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let parsed = UsageParser.parse(text)
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("Average monthly kWh").font(.headline)
                TextField("500", text: $text, axis: .vertical).lineLimit(1...8).font(.largeTitle.bold()).keyboardType(.numbersAndPunctuation).focused($focused).card()
                Text(parsed.map { "\($0.note) \(Int($0.yearlyKWh.rounded()).formatted()) kWh a year." } ?? "You can also paste 12 months, one per line.").foregroundStyle(Theme.soft)
                Spacer()
                Button("Calculate") { if let parsed { dismiss(); use(parsed) } }.buttonStyle(MainButton()).disabled(parsed == nil)
            }
            .padding(20).background(Theme.ground).navigationTitle("Type usage").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear { focused = true }
    }
}

enum SampleBill {
    static func image() throws -> CGImage {
        let v: [CGFloat] = [36.2, 33.8, 25.1, 17.6, 13.4, 14.9, 13.8, 11.7, 12.3, 15.2, 21.9, 30.4, 34.6]
        let m = ["Jul", "Aug", "Sep", "Oct", "Nov", "Dec", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul"]
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1100, height: 430), format: f).image { c in
            UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 0, width: 1100, height: 430))
            func put(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: UIFont = .systemFont(ofSize: 18)) {
                let t = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: UIColor(white: 0.13, alpha: 1)]), z = t.size()
                t.draw(at: CGPoint(x: x - z.width / 2, y: y - z.height / 2))
            }
            put("Daily average usage (kWh)", 240, 36, .boldSystemFont(ofSize: 22))
            for i in 0...4 { let y = 340 - CGFloat(i) * 65; UIColor(white: 0.86, alpha: 1).setFill(); c.fill(CGRect(x: 90, y: y, width: 960, height: 1)); put("\(i * 10)", 66, y) }
            for (i, q) in v.enumerated() {
                let x = 110 + CGFloat(i) * 72
                UIColor(red: 0.18, green: 0.5, blue: 0.76, alpha: 1).setFill(); c.fill(CGRect(x: x, y: 340 - q * 6.5, width: 46, height: q * 6.5))
                put(m[i], x + 23, 360); put(i < 6 ? "2025" : "2026", x + 23, 384)
            }
            UIColor(white: 0.13, alpha: 1).setFill(); c.fill(CGRect(x: 90, y: 340, width: 960, height: 2))
        }
        guard let cg = image.cgImage else { throw BillReaderError.unreadable }
        return cg
    }
}

/// Shows where you are in a bulk set, with a way to skip a bill or stop.
struct BulkBar: View {
    var session: Session
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.fill").foregroundStyle(Theme.green).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Bill \(session.bulkPosition) of \(session.bulkTotal)").font(.subheadline.bold())
                if let f = session.currentFile { Text(f).font(.caption).foregroundStyle(Theme.soft).lineLimit(1) }
            }
            Spacer()
            Menu {
                if !session.queue.isEmpty { Button("Skip this bill") { session.next() } }
                Button("Stop bulk", role: .destructive) { session.stopBulk() }
            } label: { Text(session.queue.isEmpty ? "Last bill" : "\(session.queue.count) left").font(.subheadline).padding(.horizontal, 10).padding(.vertical, 6).background(Theme.card, in: .capsule) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}
