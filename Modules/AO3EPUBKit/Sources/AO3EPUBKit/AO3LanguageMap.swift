import Foundation

/// Maps AO3 language codes and display names to valid IETF BCP 47 language tags per the `epub-otwarchive` spec.
public enum AO3LanguageMap {

    /// Maps AO3 language short codes or display names to standard IETF BCP 47 tags.
    /// Rejects malformed or injection-containing strings by falling back to `"en"`.
    public static func bcp47Tag(for ao3Code: String?) -> String {
        guard let raw = ao3Code?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "en"
        }
        let normalized = raw.replacingOccurrences(of: "_", with: "-")

        // Known AO3 overrides where AO3 short code != BCP 47
        switch normalized {
        case "div": return "dv"         // Maldivian
        case "sla": return "cu"         // Church Slavic
        case "sun": return "su"         // Sundanese
        case "tir": return "ti"         // Tigrinya
        case "qnv": return "art-x-navi" // Na'vi
        default: break
        }

        // Map AO3 display names (otwarchive Language.name) to BCP 47 tags.
        let displayNamePrefixes: [(prefix: String, tag: String)] = [
            ("english", "en"),
            ("spanish", "es"), ("español", "es"),
            ("french", "fr"), ("français", "fr"),
            ("german", "de"), ("deutsch", "de"),
            ("italian", "it"), ("italiano", "it"),
            ("portuguese", "pt"), ("português", "pt"),
            ("russian", "ru"), ("русский", "ru"),
            ("japanese", "ja"), ("日本語", "ja"),
            ("chinese", "zh"), ("中文", "zh"),
            ("korean", "ko"), ("한국어", "ko"),
            ("arabic", "ar"), ("العربية", "ar"),
            ("czech", "cs"), ("čeština", "cs"),
            ("dutch", "nl"), ("nederlands", "nl"),
            ("polish", "pl"), ("polski", "pl"),
            ("finnish", "fi"), ("suomi", "fi"),
            ("swedish", "sv"), ("svenska", "sv"),
            ("danish", "da"), ("dansk", "da"),
            ("norwegian", "nb"), ("norsk", "nb"),
            ("turkish", "tr"), ("türkçe", "tr"),
            ("vietnamese", "vi"), ("tiếng việt", "vi"),
            ("indonesian", "id"), ("bahasa indonesia", "id"),
            ("malay", "ms"), ("bahasa melayu", "ms"),
            ("ukrainian", "uk"), ("українська", "uk"),
            ("hebrew", "he"), ("עברית", "he"),
            ("greek", "el"), ("ελληνικά", "el"),
            ("hungarian", "hu"), ("magyar", "hu"),
            ("romanian", "ro"), ("română", "ro"),
            ("catalan", "ca"), ("català", "ca"),
            ("thai", "th"), ("ไทย", "th"),
            ("hindi", "hi"), ("हिन्दी", "hi"),
            ("tagalog", "tl"), ("filipino", "fil")
        ]
        for entry in displayNamePrefixes where normalized.hasPrefix(entry.prefix) {
            return entry.tag
        }

        // Accept already-normalized 2-3 letter ISO 639 codes or strict ASCII BCP 47 subtags (e.g. "en", "en-us").
        if normalized.range(of: #"^[a-z]{2,3}(-[a-z0-9]{2,4})?$"#, options: .regularExpression) != nil {
            return normalized
        }
        return "en"
    }
}
