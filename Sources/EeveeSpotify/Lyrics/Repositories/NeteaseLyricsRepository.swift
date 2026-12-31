import Foundation

/// Lyrics source backed by NetEase Cloud Music's public web endpoints
class NeteaseLyricsRepository: LyricsRepository {
    static let shared = NeteaseLyricsRepository()

    private static let baseUrl = "https://music.163.com"
    private static let providerName = "NetEase"
    private static let headers = [
        "Referer": "https://music.163.com/",
        "Cookie": "NMTID=00OAVK3xqDG726ITU6jopU6jF2yMk0AAAGCO8l1BA; _iuqxldmzr_=32; os=pc"
    ]

    private let session: URLSession

    private init() {
        session = LyricsProviderSupport.makeSession(timeout: 12)
    }

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        guard !query.title.isEmpty, !query.primaryArtist.isEmpty else {
            throw LyricsError.noSuchSong
        }

        let songId = try findSongId(query)

        let (data, status) = try LyricsProviderSupport.perform(
            "\(Self.baseUrl)/api/song/lyric?id=\(songId)&lv=1&yv=1&tv=1&rv=1",
            session: session,
            logTag: "NetEase",
            headers: Self.headers
        )
        guard status == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw status >= 500 || status == 0 ? LyricsError.unknownError : LyricsError.noSuchSong
        }

        return try Self.parseLyricResponse(
            root,
            songId: songId,
            spotifyTrackId: query.spotifyTrackId
        )
    }

    /// Parses a decoded NetEase `/api/song/lyric` JSON dictionary into `LyricsDto` (with native `ytlrc`/`tlyric`
    /// translation when available) and publishes word-synced `KaraokeLyricsDto` when `yrc` is present.
    static func parseLyricResponse(
        _ root: [String: Any],
        songId: Int,
        spotifyTrackId: String
    ) throws -> LyricsDto {
        let yrc = (root["yrc"] as? [String: Any])?["lyric"] as? String ?? ""
        let lrc = (root["lrc"] as? [String: Any])?["lyric"] as? String ?? ""
        let ytlrc = (root["ytlrc"] as? [String: Any])?["lyric"] as? String ?? ""
        let tlyric = (root["tlyric"] as? [String: Any])?["lyric"] as? String ?? ""

        var timedLines: [TTMLWordParser.Line] = []
        if !yrc.isEmpty {
            timedLines = NeteaseYrcParser.parse(yrc)
        }
        let wordSynced = !timedLines.isEmpty
        if timedLines.isEmpty {
            timedLines = UnisonLyricsRepository.parseLrc(lrc)
        }
        timedLines = Self.droppingCredits(timedLines)

        guard !timedLines.isEmpty,
              !timedLines.contains(where: { $0.text.contains("纯音乐") }) else {
            throw LyricsError.noSuchSong
        }

        let lines = timedLines.map { LyricsLineDto(content: $0.text.lyricsNoteIfEmpty, offsetMs: $0.startMs) }

        // Prefer ytlrc (aligned to yrc timestamps) when wordSynced, falling back to tlyric.
        let rawTranslationLrc = (wordSynced && !ytlrc.isEmpty) ? ytlrc : (!tlyric.isEmpty ? tlyric : ytlrc)
        let translation = Self.parseAlignedTranslation(
            rawTranslationLrc,
            bodyOffsetsMs: lines.map(\.offsetMs),
            bodyTexts: lines.map(\.content)
        )

        let dto = LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: lines.map(\.content).canBeRomanized ? .canBeRomanized : .original,
            translation: translation,
            providerCredit: Self.providerName
        )

        if wordSynced,
           let karaoke = TTMLLyricsMapping.karaoke(
                from: timedLines,
                providerName: Self.providerName,
                providerUrl: "\(Self.baseUrl)/song?id=\(songId)",
                uploaderName: nil,
                uploaderUrl: nil,
                translation: translation
           ) {
            TTMLLyricsMapping.deliver(karaoke, trackId: spotifyTrackId)
        }

        return dto
    }

    /// Parses NetEase's timestamped translation LRC (`tlyric` / `ytlrc`) and aligns it to body lines with
    /// 500 ms tolerance, allowing missing instrumental or credit lines.
    static func parseAlignedTranslation(
        _ rawLrc: String,
        bodyOffsetsMs: [Int?],
        bodyTexts: [String]
    ) -> LyricsTranslationDto? {
        guard !rawLrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let parsed = Self.droppingCredits(UnisonLyricsRepository.parseLrc(rawLrc))
        let timed = parsed.map { (startMs: $0.startMs, text: $0.text) }
        guard let aligned = BilingualAlignment.alignSameSource(
            translationTimed: timed,
            bodyOffsetsMs: bodyOffsetsMs,
            bodyTexts: bodyTexts,
            toleranceMs: 500,
            minCoverage: 0.25
        ) else {
            return nil
        }

        let nonEmpty = aligned.compactMap { $0 }.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty,
              let lang = BilingualLanguageHelper.detectLanguage(of: nonEmpty) else {
            return nil
        }

        let dto = LyricsTranslationDto(languageCode: lang, lines: aligned.map { $0 ?? "" })
        return LyricsTranslationVerification.verified(dto, originalLines: bodyTexts)
    }

    // MARK: - Search

    static func firstArtist(_ artist: String) -> String {
        artist.components(separatedBy: ", ").first ?? artist
    }

    private func findSongId(_ query: LyricsSearchQuery) throws -> Int {
        var components = URLComponents(string: Self.baseUrl + "/api/search/pc")
        components?.queryItems = [
            URLQueryItem(name: "s", value: "\(query.title.strippedTrackTitle) \(Self.firstArtist(query.primaryArtist))"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "offset", value: "0")
        ]
        guard let url = components?.url?.absoluteString else { throw LyricsError.decodingError }

        let (data, status) = try LyricsProviderSupport.perform(url, session: session, logTag: "NetEase", headers: Self.headers)
        guard status == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let songs = (root["result"] as? [String: Any])?["songs"] as? [[String: Any]] else {
            throw LyricsError.noSuchSong
        }

        let wantedArtist = LyricsProviderSupport.normalizedForMatch(Self.firstArtist(query.primaryArtist))
        let maxDriftSeconds: Int = {
            guard let wanted = query.durationSeconds, wanted > 0 else { return 15 }
            return max(15, Int((Double(wanted) * 0.08).rounded()))
        }()

        var bestMatch: (id: Int, score: Double)?
        for song in songs {
            guard let id = song["id"] as? Int, let name = song["name"] as? String,
                  UnisonLyricsRepository.titlesAgree(name, query.title) else { continue }

            let rawArtists = (song["artists"] as? [[String: Any]] ?? song["ar"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
            let normalizedArtists = rawArtists.map(LyricsProviderSupport.normalizedForMatch)
            let artistAgrees = normalizedArtists.contains {
                !wantedArtist.isEmpty && ($0.contains(wantedArtist) || wantedArtist.contains($0))
            } || rawArtists.contains {
                LyricsMatchVerification.artistsMatch(queryArtist: query.primaryArtist, candidateArtist: $0)
            }
            guard artistAgrees else { continue }

            var durationScore = 1.0
            if let wanted = query.durationSeconds,
               let milliseconds = (song["duration"] as? Int) ?? (song["dt"] as? Int) {
                let deltaSeconds = abs(milliseconds / 1000 - wanted)
                guard deltaSeconds <= maxDriftSeconds else { continue }
                durationScore = exp(-Double(abs(milliseconds - wanted * 1000)) / 10_000.0)
            }

            let titleScore = BilingualLanguageHelper.lineSimilarity(name, query.title)
            let combined = 0.65 * titleScore + 0.35 * durationScore
            if bestMatch == nil || combined > bestMatch!.score {
                bestMatch = (id, combined)
            }
        }
        if let bestMatch { return bestMatch.id }
        throw LyricsError.noSuchSong
    }

    // MARK: - Helpers

    /// NetEase opens most lyrics with timed credit lines ("作词 : …",
    /// "作曲 : …", "翻译 : …"); they are not lyrics.
    static func droppingCredits(_ lines: [TTMLWordParser.Line]) -> [TTMLWordParser.Line] {
        var result = lines
        while let first = result.first, first.startMs < 30_000,
              BilingualLanguageHelper.isCreditLine(first.text) {
            result.removeFirst()
        }
        return result
    }
}
