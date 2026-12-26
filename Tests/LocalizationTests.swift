import Foundation

enum LocalizationTests {
    /// Override only this process's argument domain. Never invoke the persistent settings setter.
    static func forEachLanguage(_ test: (AppLanguage) throws -> Void) throws {
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let original = defaults.volatileDomain(forName: domain)
        func setArguments(_ values: [String: Any]) {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(values, forName: domain)
        }
        defer { setArguments(original) }
        for language in [AppLanguage.english, .simplifiedChinese] {
            var arguments = original
            arguments["DriftLanguage"] = language.rawValue
            setArguments(arguments)
            guard L10n.language == language, L10n.isChinese == (language == .simplifiedChinese) else {
                throw MixError("Language override failed for \(language.rawValue).")
            }
            print("Language ·", language.rawValue)
            try test(language)
        }
    }

    static func run(resources: URL) throws {
        func translations(_ language: String) throws -> [String: String] {
            let file = resources.appendingPathComponent("\(language).lproj/Localizable.strings")
            let data = try Data(contentsOf: file)
            guard let strings = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
                  !strings.isEmpty, strings.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            else { throw MixError("Missing or empty translations for \(language).") }
            return strings
        }

        let en = try translations("en"), zh = try translations("zh-Hans")
        let missing = Set(en.keys).symmetricDifference(zh.keys)
        guard missing.isEmpty else { throw MixError("Translation keys differ · \(missing.sorted())") }
        let format = try Regex(#"%(?:%|(?:\d+\$)?[-+#0 ']*\d*(?:\.\d+)?(?:hh|ll|[hljztL])?[@diuoxXfFeEgGaAcCsSp])"#)
        func placeholders(_ text: String) -> [String] {
            text.matches(of: format).map { String(text[$0.range]) }
        }
        for (key, text) in en where placeholders(text) != placeholders(zh[key] ?? "") {
            throw MixError("Format placeholders differ · \(key)")
        }
        try forEachLanguage { language in
            let title = "海边 100%"
            let expected = language == .english ? "Set “\(title)” as your wallpaper?" : "将「\(title)」设为墙纸？"
            guard L("wallpaper.confirm", title) == expected else {
                throw MixError("wallpaper.confirm failed for \(language.rawValue).")
            }
        }
        print("PASS · \(en.count) bilingual keys, placeholders, live language switching and interpolation")
    }
}
