import CoreLocation
import MapKit
import PDFKit
import Security
import SolarCore
import SwiftUI

/// Name and service address from the bill, with map, copy and bill preview.
struct CustomerCard: View {
    @Bindable var session: Session
    @State private var showingBill = false
    @State private var copied = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Customer name", text: $session.project.customerName).font(.headline)
            Divider().overlay(Theme.line)
            if session.project.serviceAddress.isEmpty {
                TextField("Service address", text: $session.project.serviceAddress)
            } else {
                Menu {
                    Link(destination: mapsURL(google: true)) { Label("Open in Google Maps", systemImage: "map") }
                    Link(destination: mapsURL(google: false)) { Label("Open in Apple Maps", systemImage: "map.fill") }
                    Button { UIPasteboard.general.string = session.project.serviceAddress; copied += 1 } label: { Label("Copy address", systemImage: "doc.on.doc") }
                    Button(role: .destructive) { session.project.serviceAddress = ""; session.project.roof = nil } label: { Label("Change address", systemImage: "pencil") }
                } label: {
                    Label(session.project.serviceAddress, systemImage: "mappin.and.ellipse").multilineTextAlignment(.leading).foregroundStyle(Theme.sky)
                }
            }
            if session.billPDF != nil {
                Divider().overlay(Theme.line)
                Button { showingBill = true } label: { Label("View bill", systemImage: "doc.text.magnifyingglass") }
            }
        }
        .card()
        .sensoryFeedback(.success, trigger: copied)
        .sheet(isPresented: $showingBill) { if let d = session.billPDF { BillPreview(data: d) } }
    }

    private func mapsURL(google: Bool) -> URL {
        let q = session.project.serviceAddress.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return URL(string: google ? "https://www.google.com/maps/search/?api=1&query=\(q)" : "https://maps.apple.com/?q=\(q)")!
    }
}

struct BillPreview: View {
    let data: Data
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            PDFKitView(data: data).ignoresSafeArea(edges: .bottom)
                .navigationTitle("Bill").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .topBarLeading) { ShareLink(item: BillFile(data: data), preview: SharePreview("Bill")) }
                }
        }
    }
}

struct BillFile: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation { DataRepresentation(exportedContentType: .pdf) { $0.data } }
}

struct PDFKitView: UIViewRepresentable {
    let data: Data
    func makeUIView(context _: Context) -> PDFView {
        let v = PDFView(); v.autoScales = true; v.document = PDFDocument(data: data); v.backgroundColor = .black; return v
    }
    func updateUIView(_: PDFView, context _: Context) {}
}

/// Panels for the system, and Google's view of the roof when a key is set.
struct RoofCard: View {
    @Bindable var session: Session
    let systemKw: Double
    @State private var coordinate: CLLocationCoordinate2D?
    @State private var checking = false
    @State private var problem: String?
    @State private var showMap = false
    @State private var details: String?
    @State private var roofFiles: [URL] = []
    @AppStorage("googleKeySet") private var keySet = false

    var body: some View {
        let needed = RoofInsight.panels(forKw: systemKw), kw = Double(needed) * RoofInsight.panelWatts / 1000
        VStack(alignment: .leading, spacing: 12) {
            Text("Roof").font(.headline)
            if showMap, let c = coordinate ?? session.project.roof.map({ CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }) {
                let layout = session.project.roof?.layout ?? []
                let outlines = session.project.roof?.orderedPlanes ?? []
                Map(initialPosition: .camera(MapCamera(centerCoordinate: c, distance: 90, heading: 0, pitch: 0))) {
                    if layout.isEmpty { Marker("", coordinate: c) }
                    if let edge = session.project.roof?.outline, edge.count >= 3 {
                        MapPolygon(coordinates: edge.map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) })
                            .foregroundStyle(Color.clear).stroke(Color.red, lineWidth: 3)
                    }
                    ForEach(Array(outlines.enumerated()), id: \.offset) { _, plane in
                        MapPolygon(coordinates: plane.outlineCorners.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
                            .foregroundStyle(Color.clear)
                            .stroke(Color.yellow, lineWidth: 1.5)
                    }
                    ForEach(Array(layout.enumerated()), id: \.offset) { i, panel in
                        MapPolygon(coordinates: panel.corners.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
                            .foregroundStyle(i < needed ? Color.blue.opacity(0.85) : Color.white.opacity(0.18))
                            .stroke(i < needed ? Color.white : Color.white.opacity(0.6), lineWidth: 1)
                    }
                }
                .mapStyle(.imagery).frame(height: 260).clipShape(.rect(cornerRadius: 12)).id("\(c.latitude),\(c.longitude)")
                if !layout.isEmpty {
                    Text(outlines.isEmpty
                         ? "Blue: the \(min(needed, layout.count)) panels for this system, south roofs first. Outlined: room for more. Every panel sits 1 ft from roof edges and ridges. A mock-up; confirm on site."
                         : "Red: the roof edge. Yellow: each roof plane. Blue: the \(min(needed, layout.count)) panels for this system, filling south, then east, west and north. Outlined: room for more. Every panel sits 1 ft from edges, ridges, hips and valleys. A mock-up; confirm on site.")
                        .font(.footnote).foregroundStyle(Theme.soft)
                }
            }
            row("Panels needed", "\(needed) × 460 W = \(kw.places(2)) kW")
            row("Panel area", "\(Int((Double(needed) * RoofInsight.panelAreaMeters2 * 10.7639).rounded()).formatted()) sq ft")
            if let r = session.project.roof {
                Divider().overlay(Theme.line)
                row("Roof fits", "\(r.maxPanels) panels, \(r.maxKw.places(2)) kW max")
                if r.segments != nil { Text(r.planes?.isEmpty == false ? "Traced from Google’s 3D roof data, with 1 ft setbacks. Google counts \(r.maxPanelsGoogle) of its own panels without them." : "With 1 ft setbacks from edges and ridges. Google counts \(r.maxPanelsGoogle) of its own panels without them.").font(.footnote).foregroundStyle(Theme.soft) }
                row("Shade", "\(r.shade.rawValue), \(Int((r.sunShare * 100).rounded()))% sun")
                if needed > r.maxPanels { Label("The system needs more panels than the roof fits.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                if r.shade == .bad { Label("Trees or other buildings shade much of the roof.", systemImage: "tree.fill").foregroundStyle(.orange) }
                Text("From Google’s \(r.imageryQuality.lowercased()) quality imagery. Confirm on site.").font(.footnote).foregroundStyle(Theme.soft)
            }
            if let problem { Text(problem).font(.subheadline).foregroundStyle(.orange) }
            if let details {
                Text(details).font(.caption.monospaced()).foregroundStyle(Theme.soft).textSelection(.enabled)
                Button("Copy details") { UIPasteboard.general.string = "Solar Estimator \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""): \(details)" }.font(.footnote)
            }
            if !session.project.serviceAddress.isEmpty {
                Button {
                    if showMap { showMap = false; return }
                    showMap = true
                    if coordinate == nil && (session.project.roof == nil || (keySet && session.project.roof?.outline == nil)) { Task { await check() } }
                } label: {
                    HStack { if checking { ProgressView() }; Text(showMap ? "Hide roof" : (keySet && session.project.roof == nil ? "Show roof and check shade" : "Show roof")) }
                }
                .buttonStyle(QuietButton()).disabled(checking)
                if showMap && keySet && session.project.roof != nil {
                    HStack {
                        Button("Check roof again") { Task { await check() } }.disabled(checking)
                        Spacer()
                        if !roofFiles.isEmpty { ShareLink("Send roof files", items: roofFiles) }
                    }.font(.footnote)
                }
                if !keySet { Text("Roof size and shade need a Google Solar API key. Add one in Settings on the home screen.").font(.footnote).foregroundStyle(Theme.soft) }
            }
        }
        .card()
    }

    struct Trouble: Error { let text: String }

    /// Traces each roof plane from Google's height map and roof mask. Throws what went wrong, step by step.
    private func planes(for roof: RoofInsight, key: String) async throws -> RoofPlanes.Found {
        func get(_ r: URLRequest, _ what: String) async throws -> Data {
            let data: Data, response: URLResponse
            do { (data, response) = try await URLSession.shared.data(for: r) } catch { throw Trouble(text: "\(what): no connection (\(error.localizedDescription))") }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["message"] as? String } ?? String(decoding: data.prefix(200), as: UTF8.self)
                throw Trouble(text: "\(what): Google said \(code). \(msg)")
            }
            return data
        }
        let json = try await get(roof.layersRequest(key: key), "3D roof data")
        guard let layers = try? JSONDecoder().decode(RoofInsight.Layers.self, from: json) else { throw Trouble(text: "3D roof data: no height map in Google’s answer") }
        guard let dr = RoofInsight.fileRequest(layers.dsmUrl, key: key), let mr = RoofInsight.fileRequest(layers.maskUrl, key: key) else { throw Trouble(text: "3D roof data: bad file links") }
        async let d = get(dr, "Height map")
        async let m = get(mr, "Roof mask")
        let (dsmData, maskData) = try await (d, m)
        let dir = FileManager.default.temporaryDirectory
        let files = [dir.appendingPathComponent("roof-height.tif"), dir.appendingPathComponent("roof-mask.tif")]
        try? dsmData.write(to: files[0]); try? maskData.write(to: files[1])
        await MainActor.run { roofFiles = files }
        return try await Task.detached(priority: .userInitiated) {
            let dsm: GeoGrid, mask: GeoGrid
            do { dsm = try GeoTIFF.read(dsmData) } catch { throw Trouble(text: "Height map couldn’t be read: \(error) (\(dsmData.count) bytes, starts \(dsmData.prefix(4).map { String(format: "%02X", $0) }.joined()))") }
            do { mask = try GeoTIFF.read(maskData) } catch { throw Trouble(text: "Roof mask couldn’t be read: \(error) (\(maskData.count) bytes)") }
            let found = RoofPlanes.find(dsm: dsm, mask: mask, roof: roof)
            guard !found.planes.isEmpty else {
                let roofPx = mask.values.filter { $0 > 0 }.count
                throw Trouble(text: "No roof planes matched. Height map \(dsm.about); mask \(mask.about), \(roofPx) roof pixels; \(roof.segments?.count ?? 0) Google sections; first pixel at \(dsm.latLng(col: 0, row: 0)), house at \(roof.latitude), \(roof.longitude)")
            }
            return found
        }.value
    }

    private func row(_ a: String, _ b: String) -> some View { HStack { Text(a); Spacer(); Text(b).fontWeight(.semibold).monospacedDigit().multilineTextAlignment(.trailing) } }

    private func check() async {
        checking = true; problem = nil
        defer { checking = false }
        do {
            guard let place = try await CLGeocoder().geocodeAddressString(session.project.serviceAddress).first, let c = place.location?.coordinate else { problem = "That address wasn’t found on the map."; return }
            coordinate = c
            guard let key = Keychain.googleKey, !key.isEmpty else { return }
            let (data, response) = try await URLSession.shared.data(for: RoofInsight.request(latitude: c.latitude, longitude: c.longitude, key: key))
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200:
                var roof = try RoofInsight.decode(data)
                session.project.roof = roof
                do { let found = try await planes(for: roof, key: key); roof.planes = found.planes; roof.outline = found.outline; session.project.roof = roof; details = nil }
                catch let t as Trouble { problem = "Roof outlines didn’t load, so panels are placed from Google’s basic roof data."; details = t.text.replacingOccurrences(of: key, with: "•••") }
                catch { problem = "Roof outlines didn’t load."; details = "\(error)" }
            case 404: problem = "Google has no roof data for this address."
            case 400, 403: problem = "Google refused the key. Check that the Solar API is turned on for it and billing is set up."
            default: problem = "Google’s roof data didn’t load. Try again."
            }
        } catch { problem = "The roof check didn’t finish. Check the connection and try again." }
    }
}

enum Keychain {
    static let account = "google-solar-api-key"
    static var googleKey: String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func setGoogleKey(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        guard !key.isEmpty else { return }
        var add = q; add[kSecValueData as String] = Data(key.utf8); add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

struct SettingsView: View {
    @State private var key = ""
    @AppStorage("googleKeySet") private var keySet = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(keySet ? "Saved. Paste a new key to replace it." : "Paste your API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if keySet { Button("Remove key", role: .destructive) { Keychain.setGoogleKey(""); keySet = false } }
                } header: { Text("Google Solar API key") } footer: {
                    Text("Used for roof size and shade. Turn on the Solar API and billing in Google Cloud, and limit the key to this app. Google charges per roof lookup (two requests: roof data and the 3D roof outline). The key is kept in this phone’s keychain.")
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { if !key.isEmpty { Keychain.setGoogleKey(key.trimmingCharacters(in: .whitespacesAndNewlines)); keySet = true }; dismiss() } }
            }
        }
    }
}

extension [UIImage] {
    /// Pages for the bill preview.
    var pdfData: Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { c in
            for image in self {
                c.beginPage()
                let s = Swift.min(612 / image.size.width, 792 / image.size.height), size = CGSize(width: image.size.width * s, height: image.size.height * s)
                image.draw(in: CGRect(x: (612 - size.width) / 2, y: (792 - size.height) / 2, width: size.width, height: size.height))
            }
        }
    }
}
