import Foundation

/// Codable, like the line and lyrics types below: downloads save them for the offline custom view.
struct KaraokeSyllableDto: Codable {
    var text: String
    var startMs: Int
    var endMs: Int
    var isPartOfWord: Bool
}

extension Array where Element == KaraokeSyllableDto {
    /// Restores word boundaries on timed units whose provider did not mark them.
    func markingWordBoundaries(lineText: String?) -> [KaraokeSyllableDto] {
        let trimmed = map { syllable -> KaraokeSyllableDto in
            var syllable = syllable
            syllable.text = syllable.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return syllable
        }

        if let lineText, !lineText.isEmpty {
            var result = trimmed
            var cursor = lineText.startIndex
            var matched = 0
            for index in result.indices where !result[index].text.isEmpty {
                while cursor < lineText.endIndex, lineText[cursor].isWhitespace {
                    cursor = lineText.index(after: cursor)
                }
                guard cursor < lineText.endIndex else { break }
                let unit = result[index].text
                let range = lineText.range(
                    of: unit,
                    options: [.caseInsensitive, .anchored],
                    range: cursor..<lineText.endIndex
                ) ?? lineText.range(
                    of: unit,
                    options: [.caseInsensitive],
                    range: cursor..<lineText.endIndex
                )
                guard let range else { continue }
                matched += 1
                cursor = range.upperBound
                result[index].isPartOfWord =
                    cursor < lineText.endIndex && !lineText[cursor].isWhitespace
            }
            let usable = trimmed.filter { !$0.text.isEmpty }.count
            if usable > 0, matched * 2 >= usable {
                if let last = result.lastIndex(where: { !$0.text.isEmpty }) {
                    result[last].isPartOfWord = false
                }
                return result
            }
        }

        // No usable line text: fall back to whitespace embedded in
        // the units themselves, when any unit carries it.
        let carriesWhitespace = contains {
            $0.text.first?.isWhitespace == true || $0.text.last?.isWhitespace == true
        }
        guard carriesWhitespace else { return self }
        var result = trimmed
        for index in result.indices {
            let endsWord = self[index].text.last?.isWhitespace == true
                || (index + 1 < count && self[index + 1].text.first?.isWhitespace == true)
            result[index].isPartOfWord = !endsWord
        }
        if let last = result.lastIndex(where: { !$0.text.isEmpty }) {
            result[last].isPartOfWord = false
        }
        return result
    }

    // isPartOfWord glues a syllable to the next one, so spacing and grouping follow the previous flag.
    var plainText: String {
        var text = ""
        var previousIsPartOfWord = false
        for syllable in self {
            if !text.isEmpty && !previousIsPartOfWord {
                text += " "
            }
            text += syllable.text
            previousIsPartOfWord = syllable.isPartOfWord
        }
        return text
    }
}

enum KaraokeTextDirection {
    case leftToRight
    case rightToLeft
}

enum LyricsTranslationOrigin: String, Codable, Equatable {
    case provider
    case crossSource
    case machine
    case user

    /// Priority rank (higher wins when upgrading a live track's translation).
    var priority: Int {
        switch self {
        case .machine: return 1
        case .crossSource: return 2
        case .provider: return 3
        case .user: return 4
        }
    }
}

struct KaraokeLineDto: Codable {
    var syllables: [KaraokeSyllableDto]
    var startMs: Int
    var endMs: Int
    var isOpposite: Bool = false
    var isBackground: Bool = false
    var translation: String? = nil

    var plainText: String { syllables.plainText }

    /// Non-empty, non-note translation text for this line, or nil if this line has no substantive translation.
    var meaningfulTranslation: String? {
        guard !isBackground else { return nil }
        guard let trimmed = translation?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "♪" else {
            return nil
        }
        return trimmed
    }

    var words: [[KaraokeSyllableDto]] {
        var result: [[KaraokeSyllableDto]] = []
        var current: [KaraokeSyllableDto] = []
        for syllable in syllables {
            if current.isEmpty || current.last?.isPartOfWord == true {
                current.append(syllable)
            } else {
                result.append(current)
                current = [syllable]
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // Hebrew/Arabic/Syriac/Thaana blocks read RTL, Latin/Cyrillic/Greek LTR; nil for lines with neither ("♪", "(2x)").
    var strongDirection: KaraokeTextDirection? {
        for scalar in plainText.unicodeScalars {
            switch scalar.value {
            case 0x0590...0x05FF,  // Hebrew
                 0x0600...0x06FF,  // Arabic (includes Persian, Urdu, etc.)
                 0x0700...0x074F,  // Syriac
                 0x0750...0x077F,  // Arabic Supplement
                 0x0780...0x07BF,  // Thaana
                 0x0800...0x085F,  // Samaritan & Mandaic
                 0x0870...0x089F,  // Arabic Extended-B
                 0x08A0...0x08FF,  // Arabic Extended-A
                 0xFB1D...0xFB4F,  // Hebrew Presentation Forms
                 0xFB50...0xFDFF,  // Arabic Presentation Forms-A
                 0xFE70...0xFEFF,  // Arabic Presentation Forms-B
                 0x10EC0...0x10EFF: // Arabic Extended-C
                return .rightToLeft
            case 0x0041...0x005A, 0x0061...0x007A,  // Basic Latin
                 0x00C0...0x00D6, 0x00D8...0x00F6, 0x00F8...0x00FF, // Latin-1 Supplement
                 0x0100...0x024F,  // Latin Extended-A & B
                 0x0370...0x03FF,  // Greek
                 0x0400...0x04FF:  // Cyrillic
                return .leftToRight
            default:
                continue
            }
        }
        return nil
    }
}

struct KaraokeLyricsDto: Codable {
    var lines: [KaraokeLineDto]

    var isRTL: Bool {
        var rtl = 0, ltr = 0
        for line in lines {
            switch line.strongDirection {
            case .rightToLeft: rtl += 1
            case .leftToRight: ltr += 1
            case nil: continue
            }
        }
        return rtl > ltr
    }

    var songWriters: [String]
    var providerCode: String?
    var providerName: String? = nil
    var providerUrl: String? = nil
    var uploaderName: String? = nil
    var uploaderUrl: String? = nil
    var makerName: String? = nil
    var makerUrl: String? = nil
    var translationLanguage: String? = nil
    var translationOrigin: LyricsTranslationOrigin? = nil
    var translationProviderName: String? = nil

    /// Whether at least one non-background line carries a substantive translation.
    var hasTranslations: Bool {
        lines.contains { $0.meaningfulTranslation != nil }
    }

    /// Indices of lines that carry a substantive translation (used by translation-only mode to omit
    /// untranslated original-language lines when original and translated lines are not 1:1).
    var translatedLineIndices: [Int] {
        lines.indices.filter { lines[$0].meaningfulTranslation != nil }
    }

    /// Returns a copy with line-level translations attached to non-background lines, leaving all
    /// word/syllable timings untouched.
    func applyingTranslations(
        _ lineTranslations: [String?],
        languageCode: String?,
        origin: LyricsTranslationOrigin,
        providerName: String?
    ) -> KaraokeLyricsDto {
        var copy = self
        var nonBgIndex = 0
        for index in copy.lines.indices {
            guard !copy.lines[index].isBackground else { continue }
            if nonBgIndex < lineTranslations.count {
                let text = lineTranslations[nonBgIndex]?.trimmingCharacters(in: .whitespacesAndNewlines)
                copy.lines[index].translation = (text?.isEmpty == false) ? text : nil
            }
            nonBgIndex += 1
        }
        if copy.hasTranslations {
            copy.translationLanguage = languageCode
            copy.translationOrigin = origin
            copy.translationProviderName = providerName
        }
        return copy
    }

    /// Returns a copy with all line translations and translation metadata removed.
    func strippingTranslations() -> KaraokeLyricsDto {
        var copy = self
        for index in copy.lines.indices {
            copy.lines[index].translation = nil
        }
        copy.translationLanguage = nil
        copy.translationOrigin = nil
        copy.translationProviderName = nil
        return copy
    }

    /// Counts for the debug log, so one device session shows which
    /// candidate carried what.
    var metadataSummary: String {
        let syllables = lines.reduce(0) { $0 + $1.syllables.count }
        let translated = lines.filter { !($0.translation?.isEmpty ?? true) }.count
        return "lines=\(lines.count) syllables=\(syllables) translated=\(translated) "
            + "writers=\(songWriters.count) provider=\(providerCode ?? "none")"
    }
}

extension KaraokeLineDto {
    private enum CodingKeys: String, CodingKey {
        case syllables, startMs, endMs, isOpposite, isBackground, translation
    }

    // Downloads saved before `isOpposite` or `translation` existed must keep decoding.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        syllables = try container.decode([KaraokeSyllableDto].self, forKey: .syllables)
        startMs = try container.decode(Int.self, forKey: .startMs)
        endMs = try container.decode(Int.self, forKey: .endMs)
        isOpposite = try container.decodeIfPresent(Bool.self, forKey: .isOpposite) ?? false
        isBackground = try container.decodeIfPresent(Bool.self, forKey: .isBackground) ?? false
        translation = try container.decodeIfPresent(String.self, forKey: .translation)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(syllables, forKey: .syllables)
        try container.encode(startMs, forKey: .startMs)
        try container.encode(endMs, forKey: .endMs)
        try container.encode(isOpposite, forKey: .isOpposite)
        try container.encode(isBackground, forKey: .isBackground)
        try container.encodeIfPresent(translation, forKey: .translation)
    }
}

extension KaraokeLyricsDto {
    private enum CodingKeys: String, CodingKey {
        case lines, songWriters, providerCode, providerName, providerUrl
        case uploaderName, uploaderUrl, makerName, makerUrl
        case translationLanguage, translationOrigin, translationProviderName
    }

    // Downloads saved before translation metadata existed must keep decoding.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lines = try container.decode([KaraokeLineDto].self, forKey: .lines)
        songWriters = try container.decode([String].self, forKey: .songWriters)
        providerCode = try container.decodeIfPresent(String.self, forKey: .providerCode)
        providerName = try container.decodeIfPresent(String.self, forKey: .providerName)
        providerUrl = try container.decodeIfPresent(String.self, forKey: .providerUrl)
        uploaderName = try container.decodeIfPresent(String.self, forKey: .uploaderName)
        uploaderUrl = try container.decodeIfPresent(String.self, forKey: .uploaderUrl)
        makerName = try container.decodeIfPresent(String.self, forKey: .makerName)
        makerUrl = try container.decodeIfPresent(String.self, forKey: .makerUrl)
        translationLanguage = try container.decodeIfPresent(String.self, forKey: .translationLanguage)
        translationOrigin = try container.decodeIfPresent(LyricsTranslationOrigin.self, forKey: .translationOrigin)
        translationProviderName = try container.decodeIfPresent(String.self, forKey: .translationProviderName)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(lines, forKey: .lines)
        try container.encode(songWriters, forKey: .songWriters)
        try container.encodeIfPresent(providerCode, forKey: .providerCode)
        try container.encodeIfPresent(providerName, forKey: .providerName)
        try container.encodeIfPresent(providerUrl, forKey: .providerUrl)
        try container.encodeIfPresent(uploaderName, forKey: .uploaderName)
        try container.encodeIfPresent(uploaderUrl, forKey: .uploaderUrl)
        try container.encodeIfPresent(makerName, forKey: .makerName)
        try container.encodeIfPresent(makerUrl, forKey: .makerUrl)
        try container.encodeIfPresent(translationLanguage, forKey: .translationLanguage)
        try container.encodeIfPresent(translationOrigin, forKey: .translationOrigin)
        try container.encodeIfPresent(translationProviderName, forKey: .translationProviderName)
    }
}
