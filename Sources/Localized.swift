import Foundation

enum Language: String, CaseIterable {
    case es, en

    /// Idioma elegido. La primera vez se toma el de la Mac: español si lo es, inglés para los demás.
    static var current: Language = UserDefaults.standard.string(forKey: "language").flatMap(Language.init)
        ?? (Locale.preferredLanguages.first?.hasPrefix("es") == true ? .es : .en)
}

/// Texto en ambos idiomas, para lo que se guarda y puede mostrarse después de cambiar de idioma.
struct Localized: Hashable {
    let es: String
    let en: String

    init(_ es: String, _ en: String) { self.es = es; self.en = en }
    init(same text: String) { self.init(text, text) }
    init(_ error: Error) { self = (error as? DescribedError)?.text ?? Localized(same: error.localizedDescription) }

    var current: String { Language.current == .es ? es : en }
}

func t(_ es: String, _ en: String) -> String { Language.current == .es ? es : en }

protocol DescribedError: LocalizedError { var text: Localized { get } }
extension DescribedError { var errorDescription: String? { text.current } }

struct ApprowlerError: DescribedError {
    let text: Localized
    init(_ es: String, _ en: String) { text = Localized(es, en) }
}
