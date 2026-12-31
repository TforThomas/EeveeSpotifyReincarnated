import Foundation

/// Mapping from parsed TTML lines to the app's lyric models, shared by
/// the TTML-serving sources (Unison, AMLL TTML DB).
enum TTMLLyricsMapping {
    /// Selects the best translation embedded in parsed TTML lines for `preferredLanguage`, falling back
    /// to any non-original translation present when an exact target match is unavailable.
    static func translation(
        from lines: [TTMLWordParser.Line],
        preferredLanguage: String
    ) -> LyricsTranslationDto? {
        let leadLines = lines.filter { !$0.isBackground }
        guard !leadLines.isEmpty else { return nil }

        // Gather all language keys appearing across lead lines, in deterministic frequency order.
        var langCounts: [String: Int] = [:]
        for line in leadLines {
            for (lang, text) in line.translations where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                langCounts[lang, default: 0] += 1
            }
        }
        guard !langCounts.isEmpty else { return nil }

        let sortedKeys = langCounts.keys.sorted { (langCounts[$0] ?? 0) > (langCounts[$1] ?? 0) }
        let chosenKey: String
        if let preferred = BilingualLanguageHelper.pickBestLanguageKey(
            from: sortedKeys.filter { $0 != "default" },
            targetCode: preferredLanguage
        ) {
            chosenKey = preferred
        } else {
            chosenKey = sortedKeys[0]
        }

        let translatedLines = leadLines.map { $0.translations[chosenKey] ?? "" }
        let nonEmpty = translatedLines.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }

        let resolvedLang: String
        if chosenKey == "default" {
            resolvedLang = BilingualLanguageHelper.detectLanguage(of: nonEmpty) ?? preferredLanguage
        } else {
            let canonical = BilingualLanguageHelper.canonicalCode(chosenKey)
            if canonical == "zh-Hans" || canonical == "zh-Hant" {
                resolvedLang = canonical
            } else if canonical.hasPrefix("zh") {
                resolvedLang = BilingualLanguageHelper.detectChineseScript(nonEmpty.joined(separator: "\n"))
            } else {
                resolvedLang = canonical.isEmpty
                    ? (BilingualLanguageHelper.detectLanguage(of: nonEmpty) ?? preferredLanguage)
                    : canonical
            }
        }

        return LyricsTranslationDto(languageCode: resolvedLang, lines: translatedLines)
    }

    static func karaoke(
        from lines: [TTMLWordParser.Line],
        providerName: String,
        providerUrl: String?,
        uploaderName: String?,
        uploaderUrl: String?,
        translation: LyricsTranslationDto? = nil
    ) -> KaraokeLyricsDto? {
        let wordLines = lines.filter { !$0.tokens.isEmpty }
        guard wordLines.contains(where: { Set($0.tokens.map(\.startMs)).count > 1 }) else { return nil }

        let mainAgent = lines.compactMap(\.agent).first
        let leadIndexMap: [Int: Int] = {
            var map: [Int: Int] = [:]
            var leadCounter = 0
            for (idx, line) in lines.enumerated() where !line.isBackground {
                map[idx] = leadCounter
                leadCounter += 1
            }
            return map
        }()

        var karaokeLines: [KaraokeLineDto] = []
        var hasAnyTranslation = false
        for (originalIndex, line) in lines.enumerated() where !line.tokens.isEmpty {
            var lineTranslation: String? = nil
            if !line.isBackground,
               let leadIdx = leadIndexMap[originalIndex],
               let trLines = translation?.lines,
               leadIdx < trLines.count {
                let text = trLines[leadIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    lineTranslation = text
                    hasAnyTranslation = true
                }
            }
            karaokeLines.append(KaraokeLineDto(
                syllables: line.tokens.map {
                    KaraokeSyllableDto(text: $0.text, startMs: $0.startMs, endMs: $0.endMs, isPartOfWord: $0.gluedToNext)
                },
                startMs: line.startMs,
                endMs: line.endMs,
                isOpposite: line.agent != nil && line.agent != mainAgent,
                isBackground: line.isBackground,
                translation: lineTranslation
            ))
        }

        return KaraokeLyricsDto(
            lines: karaokeLines,
            songWriters: [],
            providerCode: nil,
            providerName: providerName,
            providerUrl: providerUrl,
            uploaderName: uploaderName,
            uploaderUrl: uploaderUrl,
            translationLanguage: hasAnyTranslation ? translation?.languageCode : nil,
            translationOrigin: hasAnyTranslation ? .provider : nil,
            translationProviderName: hasAnyTranslation ? providerName : nil
        )
    }

    static func deliver(_ karaoke: KaraokeLyricsDto, trackId: String) {
        if LyricsDownloadHTTP.isDownloading {
            LyricsDownloadHTTP.downloadedKaraoke = karaoke
        } else {
            KaraokeLyricsStore.shared.recordParsed(trackId: trackId, lyrics: karaoke)
        }
    }
}
