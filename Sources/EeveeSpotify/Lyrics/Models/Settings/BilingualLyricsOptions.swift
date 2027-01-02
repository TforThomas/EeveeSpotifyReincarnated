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

/// Which text lines are rendered in real-time lyrics views and native lyrics.
enum BilingualDisplayMode: String, Codable, CaseIterable, Hashable {
    /// Original lyrics only (bilingual translation hidden).
    case originalOnly
    /// Original lyrics with translated subtitle underneath.
    case bilingual
    /// Translated text as primary line (gracefully falls back to original when a line has no translation).
    case translationOnly

    var displayName: String {
        "bilingual_display_mode_\(rawValue)".localized
    }
}

/// Preferred translation source selectable manually from the playback sheet or settings.
enum BilingualTranslationSourcePreference: String, Codable, CaseIterable, Hashable {
    case auto
    case netease
    case amll
    case lrcRed
    case liriQo
    case unison
    case appleTranslate

    var displayName: String {
        switch self {
        case .auto: return "bilingual_tr_source_auto".localized
        case .netease: return "NetEase"
        case .amll: return "AMLL TTML DB"
        case .lrcRed: return "lrc.red"
        case .liriQo: return "LiriQo"
        case .unison: return "Unison"
        case .appleTranslate: return "bilingual_tr_source_apple".localized
        }
    }
}

/// How bilingual translations appear inside Spotify's native lyrics view (Channel A).
enum BilingualNativeDisplayMode: String, Codable, CaseIterable, Hashable {
    /// Formats each lyric row according to `displayMode` (`Original\nTranslation` or `Translation`),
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

/// Controls how detailed the translation control sheet on the lyrics playback page appears.
enum BilingualPlaybackSheetStyle: String, Codable, CaseIterable, Hashable {
    /// Minimal sheet showing only the 3 display mode switches (Lyrics Only / Bilingual / Translation Only).
    case compact
    /// Full sheet including display modes, manual translation source picker, manual lyrics source picker, and target language.
    case full

    var displayName: String {
        "bilingual_sheet_style_\(rawValue)".localized
    }
}

/// Maximum number of translated songs retained on disk inside `Library/Caches/EeveeSpotify/BilingualCache`.
enum BilingualCacheLimit: Int, Codable, CaseIterable, Hashable {
    case off = 0
    case entries50 = 50
    case entries100 = 100
    case entries200 = 200
    case entries500 = 500
    case entries1000 = 1000

    var displayName: String {
        switch self {
        case .off: return "bilingual_cache_limit_off".localized
        default: return String(format: "bilingual_cache_limit_count".localized, rawValue)
        }
    }
}

/// How many upcoming tracks in the queue have their translations silently pre-warmed into cache.
enum BilingualPrefetchCount: Int, Codable, CaseIterable, Hashable {
    /// Follows the lyrics cascade prefetch window (or 2 tracks when cascade is off).
    case followLyrics = -1
    case off = 0
    case songs1 = 1
    case songs3 = 3
    case songs5 = 5
    case songs10 = 10

    var displayName: String {
        switch self {
        case .followLyrics: return "bilingual_prefetch_follow_lyrics".localized
        case .off: return "bilingual_prefetch_off".localized
        default: return String(format: "bilingual_prefetch_count".localized, rawValue)
        }
    }
}

/// User-configurable preferences for the bilingual real-time lyrics engine.
struct BilingualLyricsOptions: Codable, Hashable {
    var enabled: Bool = true
    var displayMode: BilingualDisplayMode = .bilingual
    var targetLanguage: BilingualTargetLanguage = .auto
    var preferredTranslationSource: BilingualTranslationSourcePreference = .auto
    /// Controls complexity of the playback-page translation sheet (compact vs full).
    var playbackSheetStyle: BilingualPlaybackSheetStyle = .full
    /// Maximum number of translation cache entries retained in `Library/Caches`.
    var cacheLimit: BilingualCacheLimit = .entries500
    /// Number of upcoming tracks to silently pre-warm translations for (or follow lyrics prefetch).
    var prefetchCount: BilingualPrefetchCount = .followLyrics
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

    /// Effective display mode taking the master `enabled` toggle into account.
    var effectiveDisplayMode: BilingualDisplayMode {
        enabled ? displayMode : .originalOnly
    }

    /// Updates both `displayMode` and `enabled` together so the playback sheet and settings stay in sync.
    mutating func setDisplayMode(_ mode: BilingualDisplayMode) {
        displayMode = mode
        enabled = (mode != .originalOnly)
    }

    init(
        enabled: Bool = true,
        displayMode: BilingualDisplayMode = .bilingual,
        targetLanguage: BilingualTargetLanguage = .auto,
        preferredTranslationSource: BilingualTranslationSourcePreference = .auto,
        playbackSheetStyle: BilingualPlaybackSheetStyle = .full,
        cacheLimit: BilingualCacheLimit = .entries500,
        prefetchCount: BilingualPrefetchCount = .followLyrics,
        crossSourceLookup: Bool = true,
        systemTranslationFallback: Bool = true,
        showInCustomView: Bool = true,
        nativeDisplayMode: BilingualNativeDisplayMode = .dualLine,
        showSourceAttribution: Bool = true
    ) {
        self.enabled = enabled
        self.displayMode = displayMode
        self.targetLanguage = targetLanguage
        self.preferredTranslationSource = preferredTranslationSource
        self.playbackSheetStyle = playbackSheetStyle
        self.cacheLimit = cacheLimit
        self.prefetchCount = prefetchCount
        self.crossSourceLookup = crossSourceLookup
        self.systemTranslationFallback = systemTranslationFallback
        self.showInCustomView = showInCustomView
        self.nativeDisplayMode = nativeDisplayMode
        self.showSourceAttribution = showSourceAttribution
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case displayMode
        case targetLanguage
        case preferredTranslationSource
        case playbackSheetStyle
        case cacheLimit
        case prefetchCount
        case crossSourceLookup
        case systemTranslationFallback
        case showInCustomView
        case nativeDisplayMode
        case showSourceAttribution
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        if let rawDisplay = try container.decodeIfPresent(String.self, forKey: .displayMode),
           let parsed = BilingualDisplayMode(rawValue: rawDisplay) {
            displayMode = parsed
        } else {
            displayMode = enabled ? .bilingual : .originalOnly
        }
        if let rawLang = try container.decodeIfPresent(String.self, forKey: .targetLanguage) {
            targetLanguage = BilingualTargetLanguage(rawValue: rawLang) ?? .auto
        } else {
            targetLanguage = .auto
        }
        if let rawSource = try container.decodeIfPresent(String.self, forKey: .preferredTranslationSource) {
            preferredTranslationSource = BilingualTranslationSourcePreference(rawValue: rawSource) ?? .auto
        } else {
            preferredTranslationSource = .auto
        }
        if let rawStyle = try container.decodeIfPresent(String.self, forKey: .playbackSheetStyle) {
            playbackSheetStyle = BilingualPlaybackSheetStyle(rawValue: rawStyle) ?? .full
        } else {
            playbackSheetStyle = .full
        }
        if let rawLimit = try container.decodeIfPresent(Int.self, forKey: .cacheLimit) {
            cacheLimit = BilingualCacheLimit(rawValue: rawLimit) ?? .entries500
        } else {
            cacheLimit = .entries500
        }
        if let rawPrefetch = try container.decodeIfPresent(Int.self, forKey: .prefetchCount) {
            prefetchCount = BilingualPrefetchCount(rawValue: rawPrefetch) ?? .followLyrics
        } else {
            prefetchCount = .followLyrics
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
        try container.encode(displayMode.rawValue, forKey: .displayMode)
        try container.encode(targetLanguage.rawValue, forKey: .targetLanguage)
        try container.encode(preferredTranslationSource.rawValue, forKey: .preferredTranslationSource)
        try container.encode(playbackSheetStyle.rawValue, forKey: .playbackSheetStyle)
        try container.encode(cacheLimit.rawValue, forKey: .cacheLimit)
        try container.encode(prefetchCount.rawValue, forKey: .prefetchCount)
        try container.encode(crossSourceLookup, forKey: .crossSourceLookup)
        try container.encode(systemTranslationFallback, forKey: .systemTranslationFallback)
        try container.encode(showInCustomView, forKey: .showInCustomView)
        try container.encode(nativeDisplayMode.rawValue, forKey: .nativeDisplayMode)
        try container.encode(showSourceAttribution, forKey: .showSourceAttribution)
    }
}
