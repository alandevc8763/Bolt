import Foundation

/// Bolt speaks English and Traditional Chinese. macOS picks one from the user's language
/// list (or from Bolt's own setting) when the app starts; anything else gets English.
enum Language: String {
    case english = "en", chinese = "zh-Hant"

    static var current = Language(ProcessInfo.processInfo.environment["BOLT_LANG"] ?? Bundle.main.preferredLocalizations.first ?? "")

    init(_ identifier: String) { self = identifier.hasPrefix("zh") ? .chinese : .english }
}

extension Language {
    /// The language chosen for Bolt itself, here or in System Settings; nil follows the system.
    static var chosen: Language? {
        get {
            let own = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) }
            return (own?["AppleLanguages"] as? [String])?.first.map(Language.init)
        }
        set {
            if let newValue { UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages") }
            else { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        }
    }
}

/// Both texts stay next to the code that shows them. `scripts/check.sh` rejects Chinese text
/// that is not the second argument of this function.
func L(_ english: @autoclosure () -> String, _ chinese: @autoclosure () -> String) -> String {
    Language.current == .chinese ? chinese() : english()
}

func plural(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
