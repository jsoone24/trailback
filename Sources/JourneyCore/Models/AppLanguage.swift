import Foundation

/// The language the app's text is shown in. Korean text is the key of every string; English comes
/// from the app's `en.lproj` table. Where no English table is reachable (tests, tools), Korean.
/// The language chosen by the program that hosts the core (trailbackd's `--language`), set before anything reads `AppLanguage`;
/// without it the language is the system's, as the app's text tables allow.
public enum AppLanguageOverride {
    public nonisolated(unsafe) static var code: String?
}

public enum AppLanguage {
    public static let isEnglish: Bool = {
        if let code = AppLanguageOverride.code { return code.lowercased().hasPrefix("en") }
        guard Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "en") != nil
        else { return false }
        return Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
    }()
    /// The locale for dates and names: English or Korean.
    public static var locale: Locale { Locale(identifier: isEnglish ? "en_US" : "ko_KR") }
    /// Place-name languages to try, in order (`OfflineNames.preferred`): the reader's language, then the
    /// place's own (local) name. A place with no name in the reader's language reads by its original name,
    /// never by a third language standing in for it. The reader's language is the first of the system's
    /// preferred languages; a Korean or English reader, and any run without the app's text tables (tests,
    /// tools), reads by the app's language as before.
    /// Worked out once, as `isEnglish` is: it is read for every name on screen.
    public static let placeNameLanguages: [String] = placeNameLanguages(english: isEnglish, preferred: readerLanguages)
    static func placeNameLanguages(english: Bool) -> [String] { english ? ["en", "local"] : ["ko", "local"] }
    /// `english` is the app's language; `preferred` the system's preferred languages, first the reader's.
    public static func placeNameLanguages(english: Bool, preferred: [String]) -> [String] {
        guard let first = preferred.first, let base = Locale.Language(identifier: first).languageCode?.identifier.lowercased(),
              base != "ko", base != "en" else { return placeNameLanguages(english: english) }
        return OfflineNames.codes(for: first) + ["local"]
    }
    /// The place-name languages besides Korean and English the reader's names are read in: none for a
    /// Korean or English reader.
    public static let otherPlaceNameLanguages: [String] = placeNameLanguages.filter { !["ko", "en", "local"].contains($0) }
    /// The system's preferred languages, only where the app's text tables are there to be chosen from.
    static let readerLanguages: [String] = {
        guard Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "en") != nil else { return [] }
        return Locale.preferredLanguages
    }()
    /// A fixed Korean text the app saved or passed along as it is, shown in the reader's language:
    /// its English line when the table has one; the text unchanged in Korean.
    public static func shown(_ saved: String) -> String {
        isEnglish ? String(localized: String.LocalizationValue(saved)) : saved
    }
    /// Whether a place name reads in the app's language: in Korean, one with Hangul; in English, one
    /// written only in Latin letters (a name in another script, Korean included, does not).
    public static func reads(_ name: String) -> Bool { reads(name, english: isEnglish) }
    static func reads(_ name: String, english: Bool) -> Bool {
        let letters = name.unicodeScalars.filter(\.properties.isAlphabetic)
        guard !letters.isEmpty else { return false }
        // Latin, its extensions and modifier letters (the okina of Hawaiʻi), and fullwidth Latin.
        if english { return letters.allSatisfy { $0.value < 0x0370 || (0x1D00...0x1EFF).contains($0.value) || (0x2C60...0x2C7F).contains($0.value)
            || (0xA720...0xA7FF).contains($0.value) || (0xFF21...0xFF5A).contains($0.value) } }
        return letters.contains { (0xAC00...0xD7A3).contains($0.value) || (0x1100...0x11FF).contains($0.value) || (0x3130...0x318F).contains($0.value) }
    }
}

public extension AppLanguage {
    /// "6장" / "사진 6장" in Korean; "1 photo" / "6 photos" in English.
    static func photos(_ count: some CustomStringConvertible, prefixed: Bool = false) -> String {
        let n = String(describing: count)
        if isEnglish { return n == "1" ? "1 photo" : "\(n) photos" }
        return prefixed ? "사진 \(n)장" : "\(n)장"
    }
    /// "3일" in Korean; "1 day" / "3 days" in English.
    static func days(_ count: some CustomStringConvertible) -> String {
        let n = String(describing: count)
        if isEnglish { return n == "1" ? "1 day" : "\(n) days" }
        return "\(n)일"
    }
}
