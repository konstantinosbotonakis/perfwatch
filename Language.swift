import SwiftUI

final class LanguageSetting: ObservableObject {
    static let shared = LanguageSetting()
    @Published private(set) var language = Language.saved(in: Updater.state)

    private init() { Catalog.current = Catalog(language) }

    // Call before anything else. macOS picks the language of its own error messages once per launch.
    static func start() {
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleLanguages"] = [shared.language.rawValue]
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    func choose(_ value: Language) throws {
        let file = Language.file(in: Updater.state)
        try Data(value.rawValue.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        Catalog.current = Catalog(value)
        language = value
    }
}

// A view whose inputs did not change would keep its old words, so a new language starts a new view.
struct Root<Content: View>: View {
    @ObservedObject private var setting = LanguageSetting.shared
    @ViewBuilder let content: () -> Content
    var body: some View { content().id(setting.language).environment(\.locale, Catalog.current.locale) }
}

struct LanguageMenu: View {
    @ObservedObject private var setting = LanguageSetting.shared
    let failed: (Error) -> Void
    var body: some View {
        Picker(selection: Binding(get: { setting.language }, set: { value in
            do { try setting.choose(value) } catch { failed(error) }
        })) {
            ForEach(Language.allCases, id: \.self) { Text(Phrase("language.name").text(in: Catalog($0))).tag($0) }
        } label: { Label(L("language.menu"), systemImage: "globe") }
    }
}

// Errors keep a phrase, so a message on screen changes with the language.
protocol Explained: LocalizedError { var phrase: Phrase { get } }
extension Explained { var errorDescription: String? { phrase.text } }
extension Error {
    var phrase: Phrase { (self as? Explained)?.phrase ?? Phrase("error.system", ["message": .text(localizedDescription)]) }
}
