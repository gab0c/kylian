import Foundation
import NaturalLanguage

/// Works with the languages the user speaks, which are kept as identifiers such as "pt-BR".
public enum SpokenLanguages {
    /// The languages the phone is set to. People usually speak those.
    public static var ofPhone: [String] { unique(Locale.preferredLanguages) }

    /// The language without its region, such as "pt".
    public static func code(_ identifier: String) -> String {
        Locale(identifier: identifier).language.languageCode?.identifier ?? identifier
    }

    /// One entry per language, because speech models don't care about the region.
    public static func unique(_ identifiers: [String]) -> [String] {
        var seen: Set<String> = []
        return identifiers.filter { seen.insert(code($0)).inserted }
    }

    public static func name(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// Such as "English and Portuguese".
    public static func names(_ identifiers: [String]) -> String {
        identifiers
            .map { Locale.current.localizedString(forLanguageCode: code($0)) ?? $0 }
            .formatted(.list(type: .and))
    }

    /// Whether `text` is all in English. "Um" and "nous nous" are only mistakes there.
    public static func isEnglish(_ text: String, spoken: [String]) -> Bool {
        let codes = Set(spoken.map(code))
        guard codes.contains("en") else { return codes.isEmpty }
        guard codes.count > 1 else { return true }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = codes.map { NLLanguage($0) }
        recognizer.processString(text)
        // Mixed sentences score lower than this.
        return (recognizer.languageHypotheses(withMaximum: codes.count)[.english] ?? 0) > 0.9
    }
}
