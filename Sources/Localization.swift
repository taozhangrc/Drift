import Foundation

enum AppLanguage: String, CaseIterable {
    case system, english = "en", simplifiedChinese = "zh-Hans"

    var title: String {
        switch self {
        case .system: return L("language.system")
        case .english: return L("language.english")
        case .simplifiedChinese: return L("language.chinese")
        }
    }
}

enum L10n {
    private static let preferenceKey = "DriftLanguage"
    private static let systemLanguage: AppLanguage =
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? .simplifiedChinese : .english

    static var language: AppLanguage {
        get { UserDefaults.standard.string(forKey: preferenceKey).flatMap(AppLanguage.init) ?? .system }
        set {
            if newValue == .system {
                UserDefaults.standard.removeObject(forKey: preferenceKey)
            } else {
                UserDefaults.standard.set(newValue.rawValue, forKey: preferenceKey)
            }
        }
    }

    static var isChinese: Bool {
        switch language {
        case .system: return systemLanguage == .simplifiedChinese
        case .simplifiedChinese: return true
        case .english: return false
        }
    }
    static var locale: Locale { Locale(identifier: isChinese ? "zh-Hans" : "en") }

    private static func resources(_ language: AppLanguage) -> Bundle {
        guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }
    private static let english = resources(.english)
    private static let chinese = resources(.simplifiedChinese)
    static var bundle: Bundle { isChinese ? chinese : english }
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    let template = L10n.bundle.localizedString(forKey: key, value: nil, table: nil)
    return arguments.isEmpty ? template : String(format: template, arguments: arguments)
}
