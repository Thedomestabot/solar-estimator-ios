import CryptoKit
import SolarCore
import SwiftUI

/// One bill picked for a bulk run, read ahead of time so duplicates can be spotted.
struct StagedBill: Identifiable {
    enum State { case reading, ready, unreadable }
    let id = UUID()
    var name: String
    var folder: String
    var data: Data
    var hash: String
    var state: State = .reading
    var reading: BillReading?
    var pdf: Data?
    var flag: String?
    /// Whether it goes into the run. Duplicates start left out; your choice wins after that.
    var include = true
    var chosen = false
    var address: String { reading?.info.address ?? "" }
    var customer: String { reading?.info.name ?? "" }
}

extension Session {
    /// Adds files to the bulk list, reads each one, and flags duplicates.
    func addToBulk(_ urls: [URL], saved: [SavedQuote]) {
        var added: [UUID] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let bill = StagedBill(name: url.deletingPathExtension().lastPathComponent, folder: url.deletingLastPathComponent().lastPathComponent, data: data, hash: hash)
            staged.append(bill); added.append(bill.id)
        }
        if let last = urls.last { lastFolder = last.deletingLastPathComponent() }
        flagDuplicates(saved: saved)
        Task {
            for id in added {
                guard let data = staged.first(where: { $0.id == id })?.data else { continue }
                let result = await Task.detached(priority: .userInitiated) { Result { try Session.read(data) } }.value
                guard let i = staged.firstIndex(where: { $0.id == id }) else { continue }
                switch result {
                case .success(let (r, pdf)): staged[i].reading = r; staged[i].pdf = pdf; staged[i].state = .ready
                case .failure: staged[i].state = .unreadable
                }
                flagDuplicates(saved: saved)
            }
        }
    }

    /// Same file twice, the same service address twice, or an address already saved: flagged and left out unless you say otherwise.
    func flagDuplicates(saved: [SavedQuote]) {
        var seenAddress: [String: String] = [:], seenFile: [String: String] = [:]
        var savedAddress: [String: String] = [:]
        for q in saved { let k = BillInfo.addressKey(q.address ?? q.project?.serviceAddress ?? ""); if !k.isEmpty { savedAddress[k] = q.name } }
        for i in staged.indices {
            var flag: String?
            let key = BillInfo.addressKey(staged[i].address)
            if let other = seenFile[staged[i].hash] { flag = "Same file as \(other)" }
            else if !key.isEmpty, let other = seenAddress[key] { flag = "Same address as \(other)" }
            else if !key.isEmpty, let q = savedAddress[key] { flag = "Already saved as \(q)" }
            seenFile[staged[i].hash] = seenFile[staged[i].hash] ?? staged[i].name
            if !key.isEmpty { seenAddress[key] = seenAddress[key] ?? staged[i].name }
            staged[i].flag = flag
            if !staged[i].chosen { staged[i].include = flag == nil }
        }
    }

    var bulkReady: [StagedBill] { staged.filter { $0.include && $0.state == .ready } }

    func startStaged() {
        let bills = bulkReady.map { QueuedBill(name: $0.name, data: $0.data, reading: $0.reading, pdf: $0.pdf) }
        staged = []; showingBulk = false
        startBulk(bills)
    }
}

/// Collects bills from any number of folders, shows duplicates, then starts the run.
struct BulkView: View {
    @Bindable var session: Session
    var saved: [SavedQuote]
    @State private var picking = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { picking = true } label: { Label(session.staged.isEmpty ? "Pick bills" : "Add more bills", systemImage: "plus.circle.fill") }
                    if let f = session.lastFolder { Text("Opens in \(f.lastPathComponent), the last folder you used.").font(.footnote).foregroundStyle(Theme.soft) }
                }
                .listRowBackground(Theme.card)
                if !session.staged.isEmpty {
                    Section {
                        ForEach($session.staged) { $bill in row($bill) }
                            .onDelete { session.staged.remove(atOffsets: $0); session.flagDuplicates(saved: saved) }
                    } header: {
                        Text("\(session.staged.count) bills picked")
                    } footer: {
                        let flagged = session.staged.filter { $0.flag != nil }.count
                        if flagged > 0 { Text("\(flagged) possible duplicate\(flagged == 1 ? "" : "s") left out. Turn one on to include it anyway.") }
                    }
                    .listRowBackground(Theme.card)
                }
            }
            .scrollContentBackground(.hidden).background(Theme.ground)
            .navigationTitle("Bulk bills").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if !session.staged.isEmpty {
                    ToolbarItem(placement: .destructiveAction) { Button("Clear", role: .destructive) { session.staged = [] } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !session.staged.isEmpty {
                    let reading = session.staged.contains { $0.state == .reading }
                    VStack(spacing: 6) {
                        Text("Ready for the bulk run? Or add more bills first.").font(.subheadline).foregroundStyle(Theme.soft)
                        Button { session.startStaged() } label: {
                            Text(reading ? "Reading bills…" : "Start bulk (\(session.bulkReady.count) bills)")
                        }
                        .buttonStyle(MainButton()).disabled(reading || session.bulkReady.isEmpty)
                    }
                    .padding(16).background(.ultraThinMaterial)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result, !urls.isEmpty { session.addToBulk(urls, saved: saved) }
            }
            .fileDialogDefaultDirectory(session.lastFolder)
            .task { if session.staged.isEmpty { picking = true } }
        }
    }

    private func row(_ bill: Binding<StagedBill>) -> some View {
        let b = bill.wrappedValue
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(b.customer.isEmpty ? b.name : b.customer).font(.headline)
                switch b.state {
                case .reading: Text("Reading…").font(.subheadline).foregroundStyle(Theme.soft)
                case .unreadable: Text("Couldn’t read this bill; it will be skipped.").font(.subheadline).foregroundStyle(.orange)
                case .ready: Text(b.address.isEmpty ? "No address found" : b.address).font(.subheadline).foregroundStyle(Theme.soft).lineLimit(2)
                }
                Text("\(b.folder) / \(b.name)").font(.caption).foregroundStyle(Theme.soft).lineLimit(1)
                if let f = b.flag { Label("Possible duplicate: \(f)", systemImage: "exclamationmark.triangle.fill").font(.caption.bold()).foregroundStyle(.orange) }
            }
            Spacer()
            if b.state == .ready {
                Toggle("Include", isOn: Binding(get: { bill.wrappedValue.include }, set: { bill.wrappedValue.include = $0; bill.wrappedValue.chosen = true }))
                    .labelsHidden().tint(Theme.green)
            }
        }
        .padding(.vertical, 4)
    }
}
