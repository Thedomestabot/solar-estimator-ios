import PDFKit
import PhotosUI
import SolarCore
import SwiftData
import SwiftUI
import VisionKit

enum Screen: Hashable { case check, system, pricing }

/// The estimate being worked on.
@Observable final class Session {
    var reading: BillReading?
    var project = Project()
    var saved: SavedQuote?
    var path: [Screen] = []

    func start(_ r: BillReading) { reading = r; project = Project(); saved = nil; path = [.check] }
    func start(yearly: Double, note: String) {
        reading = nil; saved = nil
        project = Project(); project.yearlyKWh = yearly; project.usageNote = note
        path = [.system]
    }
    func open(_ q: SavedQuote) {
        guard let p = q.project else { return }
        reading = nil; saved = q; project = p; path = [.system, .pricing]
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
    @State private var photo: PhotosPickerItem?
    @State private var problem: String?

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
                            PhotosPicker(selection: $photo, matching: .images) { Text("Photos") }.buttonStyle(QuietButton())
                            Button("Files") { choosingFile = true }.buttonStyle(QuietButton())
                            Button("Type usage") { typing = true }.buttonStyle(QuietButton())
                        }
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
            .navigationDestination(for: Screen.self) { s in
                switch s {
                case .check: CheckView(session: session)
                case .system: SystemView(session: session)
                case .pricing: PricingView(session: session)
                }
            }
        }
        .overlay {
            if busy {
                VStack(spacing: 14) { ProgressView().controlSize(.large); Text("Reading the graph").font(.headline) }
                    .padding(28).background(.ultraThinMaterial, in: .rect(cornerRadius: 22))
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentCamera { image in
                scanning = false
                if let image { read { try BillReader.read(image.upright()) } }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.pdf, .image]) { if case .success(let url) = $0 { open(url) } }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { problem = "That photo could not be opened."; return }
                read { try BillReader.read(image.upright()) }
            }
        }
        .onOpenURL(perform: open)
        .sheet(isPresented: $typing) { TypeUsageView { session.start(yearly: $0.yearlyKWh, note: $0.note) } }
        .alert("Could not read the bill", isPresented: .init(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
        .task { await demo() }
    }

    private func row(_ q: SavedQuote) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(q.name).font(.headline).foregroundStyle(.white)
                Text(q.date.formatted(date: .abbreviated, time: .omitted)).font(.subheadline).foregroundStyle(Theme.soft)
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
        read {
            if let provider = CGDataProvider(data: data as CFData), data.prefix(5) == Data("%PDF-".utf8) {
                guard let pdf = CGPDFDocument(provider) else { throw BillReaderError.unreadable }
                if pdf.isEncrypted && !pdf.isUnlocked { throw LockedPDF() }
                return try BillReader.read(pdf: pdf)
            }
            guard let image = UIImage(data: data) else { throw BillReaderError.unreadable }
            return try BillReader.read(image.upright())
        }
    }

    private func read(_ work: @escaping @Sendable () throws -> BillReading) {
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try work() } }.value
            busy = false
            switch result {
            case .success(let r): session.start(r)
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
        session.start(shown)
        if name == "check" || name == "months" { return }
        session.project.yearlyKWh = r.yearlyKWh ?? 0
        session.project.months = r.usageMonths
        if name == "node" || name == "loan" || name == "pdf" { session.project.nodes = 1 }
        session.path = name == "system" || name == "node" ? [.check, .system] : [.check, .system, .pricing]
    }
}

struct LockedPDF: LocalizedError { var errorDescription: String? { "That PDF has a password. Take a screenshot of the graph instead." } }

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
    let done: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let c = VNDocumentCameraViewController(); c.delegate = context.coordinator; return c
    }
    func updateUIViewController(_: VNDocumentCameraViewController, context _: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let done: (UIImage?) -> Void
        init(_ done: @escaping (UIImage?) -> Void) { self.done = done }
        func documentCameraViewController(_: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) { done(scan.pageCount > 0 ? scan.imageOfPage(at: scan.pageCount - 1) : nil) }
        func documentCameraViewControllerDidCancel(_: VNDocumentCameraViewController) { done(nil) }
        func documentCameraViewController(_: VNDocumentCameraViewController, didFailWithError _: Error) { done(nil) }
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
