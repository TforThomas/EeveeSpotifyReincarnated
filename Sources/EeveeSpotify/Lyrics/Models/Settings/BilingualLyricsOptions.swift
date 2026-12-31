import Foundation

/// Target language for bilingual lyrics translation.
enum BilingualTargetLanguage: String, Codable, CaseIterable, Hashable {
    case auto
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en
    case ja
    case ko
    case es
    case fr
    case de
    case pt
    case ru

    /// Canonical BCP-47 language tag resolved for this preference.
    /// `.auto` resolves from `Locale.preferredLanguages`, defaulting to `zh-Hans` when Chinese or the
    /// user's primary preferred language otherwise.
    var resolvedCode: String {
        switch self {
        case .auto:
            return Self.resolvePreferredLanguage(Locale.preferredLanguages)
        default:
            return rawValue
        }
    }

    static func resolvePreferredLanguage(_ preferredLanguages: [String]) -> String {
        guard let first = preferredLanguages.first, !first.isEmpty else {
            return "en"
        }
        return canonicalLanguageCode(first)
    }

    /// Normalizes a locale or BCP-47 identifier into a canonical short code (`zh-Hans`, `zh-Hant`, `en`, ...).
    static func canonicalLanguageCode(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !cleaned.isEmpty else { return "en" }

        if cleaned.hasPrefix("zh") {
            if cleaned.contains("hant")
                || cleaned.contains("-tw")
                || cleaned.contains("-hk")
                || cleaned.contains("-mo") {
                return "zh-Hant"
            }
            return "zh-Hans"
        }

        let primary = cleaned.split(separator: "-").first.map(String.init) ?? cleaned
        return primary.isEmpty ? "en" : primary
    }

    var displayName: String {
        switch self {
        case .auto: return "bilingual_lang_auto".localized
        case .zhHans: return "简体中文 (zh-Hans)"
        case .zhHant: return "繁體中文 (zh-Hant)"
        case .en: return "English (en)"
        case .ja: return "日本語 (ja)"
        case .ko: return "한국어 (ko)"
        case .es: return "Español (es)"
        case .fr: return "Français (fr)"
        case .de: return "Deutsch (de)"
        case .pt: return "Português (pt)"
        case .ru: return "Русский (ru)"
        }
    }
}

/// How bilingual translations appear inside Spotify's native lyrics view (Channel A).
enum BilingualNativeDisplayMode: String, Codable, CaseIterable, Hashable {
    /// Appends the translation on a second line inside each lyric row (`Original\nTranslation`),
    /// working reliably across Spotify versions without requiring server-side translation flags.
    case dualLine
    /// Populates only Spotify's protobuf `LyricsData.translation` slot.
    case spotifySlot
    /// Leaves Spotify's native lyrics view untouched (bilingual only in Custom Lyrics View).
    case off

    var displayName: String {
        "bilingual_native_mode_\(rawValue)".localized
    }
}

/// User-configurable preferences for the bilingual real-time lyrics engine.
struct BilingualLyricsOptions: Codable, Hashable {
    var enabled: Bool = true
    var targetLanguage: BilingualTargetLanguage = .auto
    /// When the active lyrics source has no target-language translation, query translation-capable
    /// providers (NetEase, AMLL TTML DB, lrc.red, LiriQo) and align to the active timeline.
    var crossSourceLookup: Bool = true
    /// When no human translation is available, fall back to Apple's on-device Translation framework (iOS 18+).
    var systemTranslationFallback: Bool = true
    /// Render translated subtitles beneath each synced line in the Custom / Karaoke lyrics views.
    var showInCustomView: Bool = true
    /// Controls how translations appear in Spotify's native lyrics view.
    var nativeDisplayMode: BilingualNativeDisplayMode = .dualLine
    /// Display translation provider / machine-translation attribution in the custom lyrics footer.
    var showSourceAttribution: Bool = true

    init(
        enabled: Bool = true,
        targetLanguage: BilingualTargetLanguage = .auto,
        crossSourceLookup: Bool = true,
        systemTranslationFallback: Bool = true,
        showInCustomView: Bool = true,
        nativeDisplayMode: BilingualNativeDisplayMode = .dualLine,
        showSourceAttribution: Bool = true
    ) {
        self.enabled = enabled
        self.targetLanguage = targetLanguage
        self.crossSourceLookup = crossSourceLookup
        self.systemTranslationFallback = systemTranslationFallback
        self.showInCustomView = showInCustomView
        self.nativeDisplayMode = nativeDisplayMode
        self.showSourceAttribution = showSourceAttribution
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case targetLanguage
        case crossSourceLookup
        case systemTranslationFallback
        case showInCustomView
        case nativeDisplayMode
        case showSourceAttribution
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        if let rawLang = try container.decodeIfPresent(String.self, forKey: .targetLanguage) {
            targetLanguage = BilingualTargetLanguage(rawValue: rawLang) ?? .auto
        } else {
            targetLanguage = .auto
        }
        crossSourceLookup = try container.decodeIfPresent(Bool.self, forKey: .crossSourceLookup) ?? true
        systemTranslationFallback = try container.decodeIfPresent(Bool.self, forKey: .systemTranslationFallback) ?? true
        showInCustomView = try container.decodeIfPresent(Bool.self, forKey: .showInCustomView) ?? true
        if let rawMode = try container.decodeIfPresent(String.self, forKey: .nativeDisplayMode) {
            nativeDisplayMode = BilingualNativeDisplayMode(rawValue: rawMode) ?? .dualLine
        } else {
            nativeDisplayMode = .dualLine
        }
        showSourceAttribution = try container.decodeIfPresent(Bool.self, forKey: .showSourceAttribution) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(targetLanguage.rawValue, forKey: .targetLanguage)
        try container.encode(crossSourceLookup, forKey: .crossSourceLookup)
        try container.encode(systemTranslationFallback, forKey: .systemTranslationFallback)
        try container.encode(showInCustomView, forKey: .showInCustomView)
        try container.encode(nativeDisplayMode.rawValue, forKey: .nativeDisplayMode)
        try container.encode(showSourceAttribution, forKey: .showSourceAttribution)
    }
}
