import Foundation

extension KaraokeLyricsDto {
    /// Sentinel startMs used for manually selected unsynced lyrics (e.g. Genius) so views render all lines
    /// cleanly without auto-scrolling or false active-line highlights.
    static let unsyncedSentinelMs = Int.max / 4

    var isUnsyncedDisplay: Bool {
        !lines.isEmpty && lines.allSatisfy { $0.startMs == Self.unsyncedSentinelMs }
    }

    /// Builds custom-lyrics-view data from any source that only has line-level timing (LRCLIB, PetitLyrics,
    /// ...), or optionally from unsynced plain-text sources (e.g. manual Genius selection) when `allowUnsynced` is true.
    static func lineSynced(from dto: LyricsDto, providerName: String?, allowUnsynced: Bool = false) -> KaraokeLyricsDto? {
        guard dto.timeSynced || allowUnsynced else { return nil }

        let romanize = UserDefaults.lyricsOptions.romanization && dto.romanization == .canBeRomanized
        let japanese = romanize && LyricsRomanization.prefersJapaneseReadings(dto.lines.lazy.map(\.content))
        let translationLines = dto.translation?.lines

        let timed: [(text: String, startMs: Int, translation: String?)]
        let unsyncedMode = !dto.timeSynced
        if unsyncedMode {
            timed = dto.lines.enumerated().map { index, line in
                let translated: String?
                if let translationLines, index < translationLines.count {
                    let trimmed = translationLines[index].trimmingCharacters(in: .whitespacesAndNewlines)
                    translated = trimmed.isEmpty ? nil : trimmed
                } else {
                    translated = nil
                }
                return (line.content.trimmingCharacters(in: .whitespacesAndNewlines), Self.unsyncedSentinelMs, translated)
            }
        } else {
            timed = dto.lines.enumerated()
                .compactMap { index, line -> (text: String, startMs: Int, translation: String?)? in
                    guard let offset = line.offsetMs else { return nil }
                    let translated: String?
                    if let translationLines, index < translationLines.count {
                        let trimmed = translationLines[index].trimmingCharacters(in: .whitespacesAndNewlines)
                        translated = trimmed.isEmpty ? nil : trimmed
                    } else {
                        translated = nil
                    }
                    return (line.content.trimmingCharacters(in: .whitespacesAndNewlines), offset, translated)
                }
                .sorted { $0.startMs < $1.startMs }
        }

        var lines = [KaraokeLineDto]()
        var hasAnyTranslation = false
        for (index, entry) in timed.enumerated() {
            // Some sources end the song with an empty line that only marks when the last lyric stops.
            guard !entry.text.isEmpty else { continue }

            let text = romanize ? LyricsRomanization.romanizeLine(entry.text, japanese: japanese) : entry.text
            let words = text.split(whereSeparator: { $0.isWhitespace })
            guard !words.isEmpty else { continue }

            let nextStartMs = unsyncedMode ? Self.unsyncedSentinelMs : timed[(index + 1)...].first { $0.startMs > entry.startMs }?.startMs
            if entry.translation != nil { hasAnyTranslation = true }
            lines.append(KaraokeLineDto(
                syllables: words.map {
                    KaraokeSyllableDto(text: String($0), startMs: entry.startMs, endMs: entry.startMs, isPartOfWord: false)
                },
                startMs: entry.startMs,
                endMs: unsyncedMode ? Self.unsyncedSentinelMs : (nextStartMs ?? entry.startMs + 4000),
                translation: entry.translation
            ))
        }

        guard !lines.isEmpty else { return nil }
        return KaraokeLyricsDto(
            lines: lines,
            songWriters: [],
            providerCode: nil,
            providerName: providerName,
            translationLanguage: hasAnyTranslation ? dto.translation?.languageCode : nil,
            translationOrigin: hasAnyTranslation ? .provider : nil,
            translationProviderName: hasAnyTranslation ? (dto.providerCredit ?? providerName) : nil
        )
    }
}
