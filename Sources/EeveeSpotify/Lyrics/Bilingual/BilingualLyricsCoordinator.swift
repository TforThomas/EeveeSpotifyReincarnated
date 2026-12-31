import Foundation
import Combine

/// A pending on-device Apple Translation batch request triggered by `BilingualLyricsCoordinator`
/// and executed inside the active SwiftUI view hierarchy via `.translationTask`.
struct AppleTranslationJob: Equatable {
    let generation: UInt64
    let trackId: String
    let contentHash: String
    /// Detected canonical source language (e.g. `"en"`, `"ja"`, `"ko"`), or nil for auto-detect.
    let sourceLanguage: String?
    /// Canonical target language (e.g. `"zh-Hans"`, `"en"`).
    let targetLanguage: String
    /// Deduplicated non-empty lyric lines to translate (avoids translating repeated choruses multiple times).
    let uniqueLines: [String]
    /// For each non-background lyric line index, the index into `uniqueLines` (or nil for empty/note lines).
    let lineToUniqueIndex: [Int?]
}

/// SwiftUI-observable bridge between `BilingualLyricsCoordinator` and `.translationTask` on iOS 18+.
final class AppleTranslationBridge: ObservableObject {
    @Published var pendingJob: AppleTranslationJob?

    func schedule(_ job: AppleTranslationJob) {
        DispatchQueue.main.async {
            if self.pendingJob?.trackId == job.trackId
                && self.pendingJob?.contentHash == job.contentHash
                && self.pendingJob?.targetLanguage == job.targetLanguage {
                return
            }
            self.pendingJob = job
        }
    }

    func clear(ifTrackId trackId: String? = nil) {
        DispatchQueue.main.async {
            if let trackId, self.pendingJob?.trackId != trackId { return }
            self.pendingJob = nil
        }
    }
}

/// Generation-guarded async orchestrator for high-coverage bilingual real-time lyrics (§3, §6.2, §8):
/// - Original lyrics publish immediately without waiting on translation.
/// - Progressive enrichment priority:
///   1. Provider native translation matching target language
///   2. Persistent local translation cache (`BilingualTranslationCache`)
///   3. Bounded concurrent cross-source lookup (NetEase, AMLL TTML DB, lrc.red, LiriQo) + monotonic DP alignment
///   4. On-device Apple Translation fallback (iOS 18+) with repeated-line deduplication
/// - Every async completion validates generation + trackId + contentHash so stale songs never overwrite active UI.
final class BilingualLyricsCoordinator {
    static let shared = BilingualLyricsCoordinator()

    let appleTranslationBridge = AppleTranslationBridge()

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var activeTrackId: String?
    private var inFlightKeys = Set<String>()
    /// Language pairs the user declined to download or that Apple Translation reported unsupported this session.
    private var skippedApplePairs = Set<String>()

    private let circuitBreaker = BilingualProviderCircuitBreaker(failureThreshold: 3, cooldown: 60)
    private let workQueue = DispatchQueue(label: "com.eevee.bilingual.coordinator", qos: .userInitiated, attributes: .concurrent)

    /// Per-cross-source lookup budget (seconds, §6).
    private static let crossSourceBudgetSeconds: TimeInterval = 5.0
    /// Bounded concurrency for cross-source translation providers (§6).
    private static let maxCrossSourceConcurrency = 3

    private init() {}

    // MARK: - Lifecycle

    func invalidateForSettingsChange() {
        lock.lock()
        generation &+= 1
        inFlightKeys.removeAll()
        skippedApplePairs.removeAll()
        lock.unlock()
        appleTranslationBridge.clear()
        KaraokeLyricsStore.shared.notify()
    }

    func noteTrackChanged(_ trackId: String?) {
        lock.lock()
        let changed = activeTrackId != trackId
        if changed {
            activeTrackId = trackId
            generation &+= 1
        }
        lock.unlock()
        if changed {
            appleTranslationBridge.clear()
        }
    }

    private func currentGeneration(for trackId: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        if activeTrackId != trackId {
            activeTrackId = trackId
            generation &+= 1
        }
        return generation
    }

    private func isGenerationCurrent(_ gen: UInt64, trackId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == gen && (activeTrackId == nil || activeTrackId == trackId)
    }

    // MARK: - Synchronous cache lookup for Channel A (Spotify Native Lyrics)

    /// Instant local cache lookup for Channel A so previously translated songs render bilingually immediately
    /// without blocking Spotify's lyrics response.
    func cachedTranslation(for lines: [String], targetLanguage: String? = nil) -> LyricsTranslationDto? {
        let options = UserDefaults.bilingualLyricsOptions
        guard options.enabled else { return nil }
        let target = targetLanguage ?? options.targetLanguage.resolvedCode
        guard BilingualLanguageHelper.needsTranslation(lines: lines, targetCode: target) else { return nil }

        let hash = BilingualLanguageHelper.lyricsContentHash(lines)
        guard let cached = BilingualTranslationCache.shared.lookup(contentHash: hash, targetLanguage: target),
              cached.lines.count == lines.count else {
            return nil
        }
        return LyricsTranslationDto(
            languageCode: cached.targetLanguage,
            lines: cached.lines.map { $0 ?? "" }
        )
    }

    // MARK: - Asynchronous enrichment for Channel B (Real-Time Custom Lyrics View)

    /// Enriches a published `KaraokeLyricsDto` with bilingual translations asynchronously.
    /// Never blocks the caller or modifies existing word/line timing.
    func enrichKaraokeLyricsIfNeeded(
        trackId: String,
        lyrics: KaraokeLyricsDto,
        sourceHint: LyricsSource? = nil
    ) {
        let options = UserDefaults.bilingualLyricsOptions
        guard options.enabled, !trackId.isEmpty, !lyrics.lines.isEmpty else { return }

        let targetLang = options.targetLanguage.resolvedCode
        let nonBgLines = lyrics.lines.filter { !$0.isBackground }
        let originalTexts = nonBgLines.map(\.plainText)
        guard !originalTexts.isEmpty else { return }

        let contentHash = BilingualLanguageHelper.lyricsContentHash(originalTexts)

        // 1. Already has a target-language translation: persist to local cache for instant reuse and finish.
        if lyrics.hasTranslations,
           let existingLang = lyrics.translationLanguage,
           BilingualLanguageHelper.matchesTarget(candidateLanguage: existingLang, targetCode: targetLang) {
            let existingLines = nonBgLines.map(\.translation)
            BilingualTranslationCache.shared.save(
                contentHash: contentHash,
                targetLanguage: targetLang,
                origin: lyrics.translationOrigin ?? .provider,
                providerName: lyrics.translationProviderName ?? lyrics.providerName ?? "Provider",
                lines: existingLines
            )
            return
        }

        // 2. Skip when original lyrics are already in the user's target language.
        guard BilingualLanguageHelper.needsTranslation(lines: originalTexts, targetCode: targetLang) else {
            return
        }

        let gen = currentGeneration(for: trackId)

        // 3. Instant local cache hit (<10ms, zero network).
        if let cached = BilingualTranslationCache.shared.lookup(contentHash: contentHash, targetLanguage: targetLang),
           cached.lines.count == nonBgLines.count {
            applyAndPublish(
                trackId: trackId,
                generation: gen,
                contentHash: contentHash,
                translations: cached.lines,
                languageCode: cached.targetLanguage,
                origin: cached.origin,
                providerName: cached.providerName
            )
            return
        }

        let flightKey = "\(trackId)|\(contentHash)|\(targetLang)"
        lock.lock()
        guard inFlightKeys.insert(flightKey).inserted else {
            lock.unlock()
            return
        }
        lock.unlock()

        let primaryTimed = nonBgLines.map { BilingualAlignment.TimedLine(text: $0.plainText, startMs: $0.startMs) }

        workQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.inFlightKeys.remove(flightKey)
                self.lock.unlock()
            }

            guard self.isGenerationCurrent(gen, trackId: trackId) else { return }

            // 4. Cross-source human translation lookup (bounded concurrency + circuit breaker + 5s budget).
            if options.crossSourceLookup,
               !BilingualTranslationCache.shared.isRecentlyMissed(contentHash: contentHash, targetLanguage: targetLang) {
                if let crossHit = self.fetchCrossSourceTranslation(
                    trackId: trackId,
                    generation: gen,
                    primaryTimed: primaryTimed,
                    primaryTexts: originalTexts,
                    targetLanguage: targetLang,
                    excludingSource: sourceHint
                ) {
                    BilingualTranslationCache.shared.save(
                        contentHash: contentHash,
                        targetLanguage: crossHit.languageCode,
                        origin: .crossSource,
                        providerName: crossHit.providerName,
                        lines: crossHit.lines
                    )
                    self.applyAndPublish(
                        trackId: trackId,
                        generation: gen,
                        contentHash: contentHash,
                        translations: crossHit.lines,
                        languageCode: crossHit.languageCode,
                        origin: .crossSource,
                        providerName: crossHit.providerName
                    )
                    return
                }
            }

            guard self.isGenerationCurrent(gen, trackId: trackId) else { return }

            // 5. System on-device Apple Translation fallback (iOS 18+).
            if options.systemTranslationFallback {
                self.scheduleAppleTranslationIfEligible(
                    generation: gen,
                    trackId: trackId,
                    contentHash: contentHash,
                    originalTexts: originalTexts,
                    targetLanguage: targetLang
                )
            }
        }
    }

    // MARK: - Cross-source translation lookup

    private struct CrossSourceHit {
        let lines: [String?]
        let languageCode: String
        let providerName: String
    }

    private func fetchCrossSourceTranslation(
        trackId: String,
        generation gen: UInt64,
        primaryTimed: [BilingualAlignment.TimedLine],
        primaryTexts: [String],
        targetLanguage: String,
        excludingSource: LyricsSource?
    ) -> CrossSourceHit? {
        let resolved = resolveLyricsSearchQuery(trackId: trackId)
        let query = resolved.query

        // Translation-capable providers ordered by coverage & speed for bilingual lyrics.
        var providers: [LyricsSource] = []
        let targetIsChinese = BilingualLanguageHelper.canonicalCode(targetLanguage).hasPrefix("zh")
        if targetIsChinese {
            providers = [.netease, .amll, .lrcRed, .liriQo]
        } else {
            providers = [.amll, .lrcRed, .unison, .liriQo]
        }
        providers.removeAll { $0 == excludingSource }

        // Filter out providers requiring metadata when none is known, and those with an open circuit breaker.
        let eligible = providers.filter { source in
            if source.needsMetadata && (query.title.isEmpty || query.primaryArtist.isEmpty) {
                return false
            }
            return circuitBreaker.allowsRequest(provider: source.description)
        }
        guard !eligible.isEmpty else { return nil }

        let resultLock = NSLock()
        var winner: CrossSourceHit?
        var anyTransientError = false
        let doneSemaphore = DispatchSemaphore(value: 0)
        let concurrencyLimiter = DispatchSemaphore(value: Self.maxCrossSourceConcurrency)
        var remaining = eligible.count

        for source in eligible {
            workQueue.async { [weak self] in
                concurrencyLimiter.wait()
                defer {
                    concurrencyLimiter.signal()
                    resultLock.lock()
                    remaining -= 1
                    let allDone = remaining == 0
                    resultLock.unlock()
                    if allDone { doneSemaphore.signal() }
                }
                guard let self, self.isGenerationCurrent(gen, trackId: trackId) else { return }

                resultLock.lock()
                let alreadyWon = winner != nil
                resultLock.unlock()
                if alreadyWon { return }

                do {
                    guard let dto = try self.fetchDtoSilently(from: source, query: query) else {
                        return
                    }
                    self.circuitBreaker.recordSuccess(provider: source.description)

                    guard let tr = dto.translation,
                          BilingualLanguageHelper.matchesTarget(
                              candidateLanguage: tr.languageCode,
                              targetCode: targetLanguage
                          ) else {
                        return
                    }

                    let donorLines = dto.lines.enumerated().map { idx, line in
                        BilingualAlignment.DonorLine(
                            text: line.content,
                            startMs: line.offsetMs,
                            translation: idx < tr.lines.count ? tr.lines[idx] : nil
                        )
                    }
                    guard let aligned = BilingualAlignment.alignCrossSource(
                        primary: primaryTimed,
                        donor: donorLines
                    ) else {
                        return
                    }

                    let flatLines = aligned.translations.map { $0 ?? "" }
                    guard let verified = LyricsTranslationVerification.verified(
                        LyricsTranslationDto(languageCode: tr.languageCode, lines: flatLines),
                        originalLines: primaryTexts
                    ) else {
                        return
                    }

                    let hit = CrossSourceHit(
                        lines: verified.lines.map { $0.isEmpty ? nil : $0 },
                        languageCode: verified.languageCode,
                        providerName: dto.providerCredit ?? source.description
                    )
                    resultLock.lock()
                    if winner == nil {
                        winner = hit
                        resultLock.unlock()
                        writeDebugLog("[Bilingual] \(trackId): cross-source hit from \(hit.providerName) (lang=\(hit.languageCode), coverage=\(String(format: "%.0f%%", aligned.coverage * 100)))")
                        doneSemaphore.signal()
                    } else {
                        resultLock.unlock()
                    }
                } catch {
                    if Self.isTransientError(error) {
                        self.circuitBreaker.recordTransientFailure(provider: source.description)
                        resultLock.lock()
                        anyTransientError = true
                        resultLock.unlock()
                    }
                }
            }
        }

        _ = doneSemaphore.wait(timeout: .now() + Self.crossSourceBudgetSeconds)

        resultLock.lock()
        let finalWinner = winner
        let hadTransient = anyTransientError
        resultLock.unlock()

        if finalWinner == nil && !hadTransient {
            let contentHash = BilingualLanguageHelper.lyricsContentHash(primaryTexts)
            BilingualTranslationCache.shared.recordDefinitiveMiss(
                contentHash: contentHash,
                targetLanguage: targetLanguage
            )
        }

        return finalWinner
    }

    private func fetchDtoSilently(from source: LyricsSource, query: LyricsSearchQuery) throws -> LyricsDto? {
        let options = UserDefaults.lyricsOptions.downloadOptions
        let repo: LyricsRepository
        switch source {
        case .netease: repo = NeteaseLyricsRepository.shared
        case .amll: repo = AmllLyricsRepository.shared
        case .lrcRed: repo = LrcRedLyricsRepository.shared
        case .liriQo: repo = LiriQoLyricsRepository.shared
        case .unison: repo = UnisonLyricsRepository.shared
        default: return nil
        }
        return try repo.getLyrics(query, options: options)
    }

    private static func isTransientError(_ error: Error) -> Bool {
        if error is LyricsRequestLimitError { return true }
        if let lyricsError = error as? LyricsError {
            return lyricsError == .unknownError
        }
        if error is URLError { return true }
        return false
    }

    // MARK: - Apple Translation fallback coordination

    private func scheduleAppleTranslationIfEligible(
        generation gen: UInt64,
        trackId: String,
        contentHash: String,
        originalTexts: [String],
        targetLanguage: String
    ) {
        let detectedSource = BilingualLanguageHelper.detectLanguage(of: originalTexts)
        let pairKey = "\(detectedSource ?? "auto")->\(targetLanguage)"

        lock.lock()
        let isSkipped = skippedApplePairs.contains(pairKey)
        lock.unlock()
        if isSkipped { return }

        // Deduplicate repeated chorus lines while keeping exact index mapping (§8).
        var uniqueLines: [String] = []
        var seen: [String: Int] = [:]
        var mapping: [Int?] = []
        mapping.reserveCapacity(originalTexts.count)

        for raw in originalTexts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "♪" else {
                mapping.append(nil)
                continue
            }
            if let existingIdx = seen[trimmed] {
                mapping.append(existingIdx)
            } else {
                let nextIdx = uniqueLines.count
                seen[trimmed] = nextIdx
                uniqueLines.append(trimmed)
                mapping.append(nextIdx)
            }
        }
        guard !uniqueLines.isEmpty else { return }

        let job = AppleTranslationJob(
            generation: gen,
            trackId: trackId,
            contentHash: contentHash,
            sourceLanguage: detectedSource,
            targetLanguage: targetLanguage,
            uniqueLines: uniqueLines,
            lineToUniqueIndex: mapping
        )
        appleTranslationBridge.schedule(job)
    }

    func completeAppleTranslation(
        job: AppleTranslationJob,
        translatedByUniqueIndex: [Int: String]
    ) {
        appleTranslationBridge.clear(ifTrackId: job.trackId)
        guard !translatedByUniqueIndex.isEmpty else { return }

        let expanded: [String?] = job.lineToUniqueIndex.map { uniqueIdx in
            guard let uniqueIdx, let text = translatedByUniqueIndex[uniqueIdx] else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard expanded.contains(where: { $0 != nil }) else { return }

        BilingualTranslationCache.shared.save(
            contentHash: job.contentHash,
            targetLanguage: job.targetLanguage,
            origin: .machine,
            providerName: "Apple Translate",
            lines: expanded
        )

        applyAndPublish(
            trackId: job.trackId,
            generation: job.generation,
            contentHash: job.contentHash,
            translations: expanded,
            languageCode: job.targetLanguage,
            origin: .machine,
            providerName: "Apple Translate"
        )
        writeDebugLog("[Bilingual] \(job.trackId): Apple Translate completed (\(translatedByUniqueIndex.count) unique lines -> \(expanded.count) lyric lines)")
    }

    func recordAppleTranslationUnavailable(job: AppleTranslationJob, reason: String) {
        let pairKey = "\(job.sourceLanguage ?? "auto")->\(job.targetLanguage)"
        lock.lock()
        skippedApplePairs.insert(pairKey)
        lock.unlock()
        appleTranslationBridge.clear(ifTrackId: job.trackId)
        writeDebugLog("[Bilingual] \(job.trackId): Apple Translate skipped for \(pairKey): \(reason)")
    }

    // MARK: - Publish to live Channel B store

    private func applyAndPublish(
        trackId: String,
        generation gen: UInt64,
        contentHash: String,
        translations: [String?],
        languageCode: String,
        origin: LyricsTranslationOrigin,
        providerName: String
    ) {
        guard isGenerationCurrent(gen, trackId: trackId) else { return }
        guard let current = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) else { return }

        // Verify the lyrics in the store still match the contentHash we translated for (zero stale overwrite).
        let currentTexts = current.lines.filter { !$0.isBackground }.map(\.plainText)
        guard BilingualLanguageHelper.lyricsContentHash(currentTexts) == contentHash else { return }

        // Never downgrade a higher-priority translation already on screen.
        if current.hasTranslations,
           let existingOrigin = current.translationOrigin,
           let existingLang = current.translationLanguage,
           BilingualLanguageHelper.matchesTarget(candidateLanguage: existingLang, targetCode: languageCode),
           existingOrigin.priority >= origin.priority {
            return
        }

        let enriched = current.applyingTranslations(
            translations,
            languageCode: languageCode,
            origin: origin,
            providerName: providerName
        )
        guard enriched.hasTranslations else { return }
        KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: enriched)
    }
}
