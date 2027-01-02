import Foundation

struct LyricsDto {
    var lines: [LyricsLineDto]
    var timeSynced: Bool
    var romanization: LyricsRomanizationStatus
    var translation: LyricsTranslationDto?
    var providerCredit: String? = nil
    
    func toSpotifyLyricsData(source: String, includeTranslations: Bool = true) -> LyricsData {
        var lyricsData = LyricsData.with {
            $0.timeSynchronized = timeSynced
            $0.restriction = .unrestricted
            $0.providedBy = "\(providerCredit ?? source) (EeveeSpotify)"
        }
        
        let shouldRomanize = UserDefaults.lyricsOptions.romanization && romanization == .canBeRomanized
        let japanese = shouldRomanize && LyricsRomanization.prefersJapaneseReadings(lines.lazy.map(\.content))
        
        let bilingual = UserDefaults.bilingualLyricsOptions
        let targetLang = bilingual.targetLanguage.resolvedCode

        if lines.isEmpty {
            lyricsData.lines = [
                LyricsLine.with {
                    $0.content = "song_is_instrumental".localized
                },
                LyricsLine.with {
                    $0.content = "let_the_music_play".localized
                },
                LyricsLine.with {
                    $0.content = ""
                }
            ]
        }
        else {
            // Preserve original line indices alongside timestamps so translation lines stay aligned after sorting.
            let indexed = lines.enumerated().sorted {
                ($0.element.offsetMs ?? 0) < ($1.element.offsetMs ?? 0)
            }
            let sortedOriginalTexts = indexed.map { $0.element.content }

            let effectiveMode = includeTranslations ? bilingual.effectiveDisplayMode : .originalOnly
            let translationActive = includeTranslations && effectiveMode != .originalOnly

            // Resolve effective translation: prefer provider translation matching target language,
            // then local translation cache, then provider translation in any other non-original language.
            var effectiveTranslation: LyricsTranslationDto? = nil
            if includeTranslations {
                if let nativeTr = translation, nativeTr.lines.count == lines.count {
                    let reordered = indexed.map { nativeTr.lines[$0.offset] }
                    if translationActive && BilingualLanguageHelper.matchesTarget(candidateLanguage: nativeTr.languageCode, targetCode: targetLang) {
                        effectiveTranslation = LyricsTranslationDto(languageCode: nativeTr.languageCode, lines: reordered)
                    } else if translationActive,
                              let cached = BilingualLyricsCoordinator.shared.cachedTranslation(for: sortedOriginalTexts, targetLanguage: targetLang) {
                        effectiveTranslation = cached
                    } else {
                        effectiveTranslation = LyricsTranslationDto(languageCode: nativeTr.languageCode, lines: reordered)
                    }
                } else if translationActive,
                          let cached = BilingualLyricsCoordinator.shared.cachedTranslation(for: sortedOriginalTexts, targetLanguage: targetLang) {
                    effectiveTranslation = cached
                }
            }

            let formatNativeDual = translationActive
                && bilingual.nativeDisplayMode == .dualLine
                && effectiveTranslation != nil

            let hasSubstantiveTranslations = effectiveTranslation?.lines.contains {
                let t = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return !t.isEmpty && t != "♪"
            } ?? false
            let omitUntranslatedOriginal = formatNativeDual
                && effectiveMode == .translationOnly
                && hasSubstantiveTranslations

            lyricsData.lines = indexed.enumerated().compactMap { sortedIndex, entry in
                let baseText = shouldRomanize
                    ? LyricsRomanization.romanizeLine(entry.element.content, japanese: japanese)
                    : entry.element.content
                var finalContent = baseText
                if formatNativeDual,
                   let trLines = effectiveTranslation?.lines,
                   sortedIndex < trLines.count {
                    let trText = trLines[sortedIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                    let origTrimmed = baseText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let hasValidTr = !trText.isEmpty && trText != "♪"
                    switch effectiveMode {
                    case .bilingual:
                        if hasValidTr && !origTrimmed.isEmpty && origTrimmed != "♪" && trText != origTrimmed {
                            finalContent = "\(baseText)\n\(trText)"
                        }
                    case .translationOnly:
                        if hasValidTr {
                            finalContent = trText
                        } else if omitUntranslatedOriginal {
                            return nil
                        }
                    case .originalOnly:
                        break
                    }
                } else if omitUntranslatedOriginal {
                    return nil
                }
                return LyricsLine.with {
                    $0.content = finalContent
                    $0.offsetMs = Int32(clamping: entry.element.offsetMs ?? 0)
                }
            }

            if includeTranslations,
               let effectiveTranslation,
               !translationActive || bilingual.nativeDisplayMode != .off {
                lyricsData.translation = LyricsTranslation.with {
                    $0.languageCode = effectiveTranslation.languageCode
                    $0.lines = effectiveTranslation.lines
                }
            }
        }
        
        return lyricsData
    }
}
