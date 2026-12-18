import SolarCore
import SwiftData
import SwiftUI

@main
struct SolarEstimatorApp: App {
    var body: some Scene {
        WindowGroup { HomeView().preferredColorScheme(.dark).tint(Theme.sky) }
            .modelContainer(for: SavedQuote.self)
    }
}

enum Theme {
    static let ground = Color(red: 0.027, green: 0.075, blue: 0.118)
    static let card = Color(red: 0.071, green: 0.133, blue: 0.184)
    static let line = Color(red: 0.153, green: 0.251, blue: 0.322)
    static let soft = Color(red: 0.663, green: 0.733, blue: 0.788)
    static let green = Color(red: 0.239, green: 0.863, blue: 0.420)
    static let sky = Color(red: 0.424, green: 0.784, blue: 1)
    static let onGreen = Color(red: 0.016, green: 0.129, blue: 0.051)
}

/// A customer saved on this phone.
@Model final class SavedQuote {
    var name: String
    var date: Date
    var data: Data
    @Attribute(.externalStorage) var bill: Data?
    var address: String?
    init(name: String, project: Project) {
        self.name = name
        date = .now
        data = (try? JSONEncoder().encode(project)) ?? Data()
        address = project.serviceAddress
    }
    var project: Project? { try? JSONDecoder().decode(Project.self, from: data) }
}

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(Theme.onGreen)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Theme.green, in: .rect(cornerRadius: 16))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.medium)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Theme.card, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.line) }
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension View {
    func card(_ padding: CGFloat = 16) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading).background(Theme.card, in: .rect(cornerRadius: 20))
    }
    /// Main action pinned to the bottom of a screen.
    func bottomBar<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        safeAreaInset(edge: .bottom) { content().padding(.horizontal, 20).padding(.vertical, 12).background(Theme.ground) }
    }
}

extension Double {
    var money: String { formatted(.currency(code: "USD").precision(.fractionLength(2))) }
    var wholeMoney: String { formatted(.currency(code: "USD").precision(.fractionLength(0))) }
    func places(_ n: Int) -> String { formatted(.number.precision(.fractionLength(n))) }
}
