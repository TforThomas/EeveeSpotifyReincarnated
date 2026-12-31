import Foundation

extension CascadeMerger {
    /// Cross-source translation fusion for the cascade (§8):
    /// Preserves the primary text and word/line timing untouched, adopting a verified target-language
    /// translation from the highest-ranked candidate whose original lyrics align with the same recording.
    static func adoptTranslation(
        into merged: inout CascadeLyrics,
        from candidates: [CascadeCandidate],
        targetLanguage: String
    ) {
        guard merged.hasText else { return }

        let primaryTexts = merged.lines.map(\.content)
        guard BilingualLanguageHelper.needsTranslation(lines: primaryTexts, targetCode: targetLanguage) else {
            return
        }

        // 1. If the merged base already carries a target-language translation, make sure wordSync carries it too.
        if let existing = merged.translation,
           BilingualLanguageHelper.matchesTarget(candidateLanguage: existing.languageCode, targetCode: targetLanguage) {
            attachTranslationToWordSync(
                existing.lines.map { $0.isEmpty ? nil : $0 },
                languageCode: existing.languageCode,
                origin: .provider,
                providerName: merged.credits.first,
                in: &merged
            )
            return
        }

        let primaryTimed = merged.lines.map { BilingualAlignment.TimedLine(text: $0.content, startMs: $0.offsetMs) }

        // 2. Otherwise search candidates in cascade adoption order for a verified target-language translation.
        for candidate in candidates {
            guard let dto = candidate.dto,
                  let tr = dto.translation,
                  BilingualLanguageHelper.matchesTarget(candidateLanguage: tr.languageCode, targetCode: targetLanguage) else {
                continue
            }

            let donorLines = dto.lines.enumerated().map { index, line -> BilingualAlignment.DonorLine in
                let trLine = index < tr.lines.count ? tr.lines[index] : nil
                return BilingualAlignment.DonorLine(
                    text: line.content,
                    startMs: line.offsetMs,
                    translation: trLine
                )
            }

            guard let aligned = BilingualAlignment.alignCrossSource(
                primary: primaryTimed,
                donor: donorLines
            ) else {
                continue
            }

            let flatLines = aligned.translations.map { $0 ?? "" }
            guard let verified = LyricsTranslationVerification.verified(
                LyricsTranslationDto(languageCode: tr.languageCode, lines: flatLines),
                originalLines: primaryTexts
            ) else {
                continue
            }

            let providerName = dto.providerCredit ?? candidate.source.description
            merged.translation = verified
            attachTranslationToWordSync(
                verified.lines.map { $0.isEmpty ? nil : $0 },
                languageCode: verified.languageCode,
                origin: .crossSource,
                providerName: providerName,
                in: &merged
            )
            if !merged.credits.contains(providerName) {
                merged.credits.append(providerName)
            }
            return
        }
    }

    private static func attachTranslationToWordSync(
        _ lineTranslations: [String?],
        languageCode: String,
        origin: LyricsTranslationOrigin,
        providerName: String?,
        in merged: inout CascadeLyrics
    ) {
        guard var wordSync = merged.wordSync else { return }
        let nonBgCount = wordSync.lines.filter { !$0.isBackground }.count
        if nonBgCount == lineTranslations.count {
            wordSync = wordSync.applyingTranslations(
                lineTranslations,
                languageCode: languageCode,
                origin: origin,
                providerName: providerName
            )
            merged.wordSync = wordSync
            return
        }

        // If wordSync has slightly different blank/filtered line count, align via BilingualAlignment.
        let primaryTimed = wordSync.lines.filter { !$0.isBackground }.map {
            BilingualAlignment.TimedLine(text: $0.plainText, startMs: $0.startMs)
        }
        let donorLines = merged.lines.enumerated().map { index, line in
            BilingualAlignment.DonorLine(
                text: line.content,
                startMs: line.offsetMs,
                translation: index < lineTranslations.count ? lineTranslations[index] : nil
            )
        }
        if let aligned = BilingualAlignment.alignCrossSource(
            primary: primaryTimed,
            donor: donorLines,
            minCoverage: 0.60
        ) {
            wordSync = wordSync.applyingTranslations(
                aligned.translations,
                languageCode: languageCode,
                origin: origin,
                providerName: providerName
            )
            merged.wordSync = wordSync
        }
    }
}
