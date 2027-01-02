import Foundation
import Combine

/// Live activity status displayed as a subtle pill on the lyrics playback surface.
enum BilingualActivityStatus: Equatable {
    case idle
    case fetchingLyrics(sourceName: String)
    case fetchingTranslation(sourceName: String?)
    case appleTranslating
    case ready(summary: String)
    case unavailable(reason: String)

    var isBusy: Bool {
        switch self {
        case .fetchingLyrics, .fetchingTranslation, .appleTranslating:
            return true
        case .idle, .ready, .unavailable:
            return false
        }
    }

    var displayText: String {
        switch self {
        case .idle:
            return ""
        case .fetchingLyrics(let sourceName):
            if sourceName.isEmpty {
                return "bilingual_status_fetching_lyrics".localized
            }
            return String(format: "bilingual_status_fetching_lyrics_from".localized, sourceName)
        case .fetchingTranslation(let sourceName):
            if let sourceName, !sourceName.isEmpty {
                return String(format: "bilingual_status_fetching_translation_from".localized, sourceName)
            }
            return "bilingual_status_fetching_translation".localized
        case .appleTranslating:
            return "bilingual_status_apple_translating".localized
        case .ready(let summary):
            if summary.isEmpty {
                return "bilingual_status_ready".localized
            }
            return String(format: "bilingual_status_ready_from".localized, summary)
        case .unavailable(let reason):
            return reason
        }
    }
}

/// Main-thread SwiftUI observable state shared across the status pill, playback control sheet,
/// Eevee Karaoke view, and Spotify's native full-screen lyrics live overlay.
final class BilingualUIState: ObservableObject {
    @Published var status: BilingualActivityStatus = .idle
    /// Incremented whenever a new loading cycle begins so a dismissed status pill reappears only for new work.
    @Published var statusEpoch: UInt64 = 0
    @Published var displayMode: BilingualDisplayMode = UserDefaults.bilingualLyricsOptions.effectiveDisplayMode
    @Published var preferredTranslationSource: BilingualTranslationSourcePreference = UserDefaults.bilingualLyricsOptions.preferredTranslationSource
    @Published var targetLanguage: BilingualTargetLanguage = UserDefaults.bilingualLyricsOptions.targetLanguage
    @Published var playbackSheetStyle: BilingualPlaybackSheetStyle = UserDefaults.bilingualLyricsOptions.playbackSheetStyle
    @Published var activeManualLyricsSource: [String: LyricsSource] = [:]
    @Published var activeManualTranslationSource: [String: BilingualTranslationSourcePreference] = [:]
    /// Tracks for which Spotify's native full-screen lyrics view should render the live overlay
    /// (because display mode changed, manual source was picked, or an async translation arrived).
    @Published var nativeLiveOverrideTrackIds: Set<String> = []
    @Published var revision: UInt64 = 0
}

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
    /// True when the user explicitly chose Apple Translate and wants it to replace any existing translation.
    let forceApply: Bool

    init(
        generation: UInt64,
        trackId: String,
        contentHash: String,
        sourceLanguage: String?,
        targetLanguage: String,
        uniqueLines: [String],
        lineToUniqueIndex: [Int?],
        forceApply: Bool = false
    ) {
        self.generation = generation
        self.trackId = trackId
        self.contentHash = contentHash
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.uniqueLines = uniqueLines
        self.lineToUniqueIndex = lineToUniqueIndex
        self.forceApply = forceApply
    }
}

/// SwiftUI-observable bridge between `BilingualLyricsCoordinator` and `.translationTask` on iOS 18+.
final class AppleTranslationBridge: ObservableObject {
    @Published var pendingJob: AppleTranslationJob?

    func schedule(_ job: AppleTranslationJob) {
        DispatchQueue.main.async {
            if !job.forceApply
                && self.pendingJob?.trackId == job.trackId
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
///   3. Bounded concurrent cross-source lookup (NetEase, AMLL TTML DB, lrc.red, LiriQo, Unison) + monotonic DP alignment
///   4. On-device Apple Translation fallback (iOS 18+) with repeated-line deduplication
/// - Also coordinates live display-mode switching (`originalOnly` / `bilingual` / `translationOnly`),
///   manual lyrics/translation source switching, and real-time UI status reporting.
final class BilingualLyricsCoordinator {
    static let shared = BilingualLyricsCoordinator()

    let appleTranslationBridge = AppleTranslationBridge()
    let uiState = BilingualUIState()

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var activeTrackId: String?
    private var inFlightKeys = Set<String>()
    /// Language pairs the user declined to download or that Apple Translation reported unsupported this session.
    private var skippedApplePairs = Set<String>()
    private var statusClearWorkItem: DispatchWorkItem?
    private var statusTrackId: String?

    private var prefetchInFlightKeys = Set<String>()
    private let circuitBreaker = BilingualProviderCircuitBreaker(failureThreshold: 3, cooldown: 60)
    private let workQueue = DispatchQueue(label: "com.eevee.bilingual.coordinator", qos: .userInitiated, attributes: .concurrent)
    private let prefetchQueue = DispatchQueue(label: "com.eevee.bilingual.prefetch", qos: .utility, attributes: .concurrent)

    /// Per-cross-source lookup budget (seconds, §6).
    private static let crossSourceBudgetSeconds: TimeInterval = 5.0
    /// Bounded concurrency for cross-source translation providers (§6).
    private static let maxCrossSourceConcurrency = 3

    private init() {
        BilingualTranslationCache.shared.configureMaxDiskEntriesProvider {
            UserDefaults.bilingualLyricsOptions.cacheLimit.rawValue
        }
    }

    // MARK: - Live UI State & Status Reporting

    /// Reports live loading status ONLY for the currently playing track.
    /// Never surfaces background prefetch activity for other queued tracks, and automatically clears
    /// once loaded (or via safety watchdog if a provider stalls).
    func reportStatus(
        _ status: BilingualActivityStatus,
        forTrackId trackId: String? = nil,
        allowWhenAlreadyLoaded: Bool = false
    ) {
        // Loading finished -> hide immediately instead of leaving a lingering "ready" banner.
        let effectiveStatus: BilingualActivityStatus
        if case .ready = status {
            effectiveStatus = .idle
        } else {
            effectiveStatus = status
        }

        let playingTrackId: String?
        if effectiveStatus != .idle {
            // Strictly ignore preloads / non-playing tracks.
            guard let playing = KaraokePlaybackTracker.shared.currentTrackId(), !playing.isEmpty else {
                return
            }
            if let trackId, trackId != playing { return }

            // Once lyrics are already loaded for the playing track, don't pop up a "fetching lyrics" pill
            // for background cascade refinements unless the user manually triggered a source switch.
            if case .fetchingLyrics = effectiveStatus,
               !allowWhenAlreadyLoaded,
               KaraokeLyricsStore.shared.lyrics(forTrackId: playing)?.lines.isEmpty == false {
                return
            }
            playingTrackId = playing
        } else {
            playingTrackId = nil
        }

        DispatchQueue.main.async {
            if effectiveStatus == .idle, let trackId, let currentTrack = self.statusTrackId, currentTrack != trackId {
                return
            }

            self.statusClearWorkItem?.cancel()
            self.statusClearWorkItem = nil

            let wasIdle = self.uiState.status == .idle
            self.uiState.status = effectiveStatus
            self.statusTrackId = (effectiveStatus == .idle) ? nil : (trackId ?? playingTrackId)
            if wasIdle && effectiveStatus != .idle {
                self.uiState.statusEpoch &+= 1
            }

            switch effectiveStatus {
            case .fetchingLyrics, .fetchingTranslation:
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if self.uiState.status == effectiveStatus {
                        self.uiState.status = .idle
                        self.statusTrackId = nil
                    }
                }
                self.statusClearWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 12.0, execute: item)
            case .appleTranslating:
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if self.uiState.status == .appleTranslating {
                        self.uiState.status = .idle
                        self.statusTrackId = nil
                    }
                }
                self.statusClearWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 22.0, execute: item)
            case .unavailable:
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if case .unavailable = self.uiState.status {
                        self.uiState.status = .idle
                        self.statusTrackId = nil
                    }
                }
                self.statusClearWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: item)
            case .idle, .ready:
                break
            }
        }
    }

    /// Clears any in-progress lyrics-fetching indicator for `trackId` once lyrics are available or settled.
    func clearLyricsFetchingStatus(forTrackId trackId: String) {
        DispatchQueue.main.async {
            if case .fetchingLyrics = self.uiState.status,
               self.statusTrackId == nil || self.statusTrackId == trackId {
                self.statusClearWorkItem?.cancel()
                self.statusClearWorkItem = nil
                self.uiState.status = .idle
                self.statusTrackId = nil
            }
        }
    }

    func markNativeLiveOverride(forTrackId trackId: String?) {
        guard let trackId, !trackId.isEmpty else { return }
        DispatchQueue.main.async {
            if self.uiState.nativeLiveOverrideTrackIds.count > 24 {
                self.uiState.nativeLiveOverrideTrackIds.removeAll()
            }
            self.uiState.nativeLiveOverrideTrackIds.insert(trackId)
            self.uiState.revision &+= 1
        }
    }

    func syncStateFromUserDefaults() {
        let options = UserDefaults.bilingualLyricsOptions
        DispatchQueue.main.async {
            self.uiState.displayMode = options.effectiveDisplayMode
            self.uiState.preferredTranslationSource = options.preferredTranslationSource
            self.uiState.targetLanguage = options.targetLanguage
            self.uiState.playbackSheetStyle = options.playbackSheetStyle
            self.uiState.revision &+= 1
        }
    }

    // MARK: - Playback Controls (Display Mode, Target Language, Manual Sources)

    /// Switches between `originalOnly`, `bilingual`, and `translationOnly` live across both
    /// Spotify's native full-screen lyrics page and Eevee's custom lyrics view.
    func setDisplayMode(_ mode: BilingualDisplayMode, forTrackId trackId: String? = nil) {
        var options = UserDefaults.bilingualLyricsOptions
        options.setDisplayMode(mode)
        UserDefaults.bilingualLyricsOptions = options

        let resolvedTrackId = trackId ?? KaraokePlaybackTracker.shared.currentTrackId()

        DispatchQueue.main.async {
            self.uiState.displayMode = mode
            self.uiState.revision &+= 1
            if let resolvedTrackId, !resolvedTrackId.isEmpty {
                self.uiState.nativeLiveOverrideTrackIds.insert(resolvedTrackId)
            }
        }

        if mode == .originalOnly {
            appleTranslationBridge.clear()
            reportStatus(.idle)
        } else if let resolvedTrackId,
                  !resolvedTrackId.isEmpty,
                  let current = KaraokeLyricsStore.shared.lyrics(forTrackId: resolvedTrackId) {
            enrichKaraokeLyricsIfNeeded(trackId: resolvedTrackId, lyrics: current)
        }

        KaraokeLyricsStore.shared.notify()
    }

    /// Updates target language live from the playback control sheet and triggers re-translation.
    func setTargetLanguage(_ language: BilingualTargetLanguage, forTrackId trackId: String? = nil) {
        var options = UserDefaults.bilingualLyricsOptions
        options.targetLanguage = language
        UserDefaults.bilingualLyricsOptions = options

        let resolvedTrackId = trackId ?? KaraokePlaybackTracker.shared.currentTrackId()
        invalidateForSettingsChange()

        if let resolvedTrackId, !resolvedTrackId.isEmpty {
            markNativeLiveOverride(forTrackId: resolvedTrackId)
            if options.effectiveDisplayMode != .originalOnly,
               let current = KaraokeLyricsStore.shared.lyrics(forTrackId: resolvedTrackId) {
                enrichKaraokeLyricsIfNeeded(trackId: resolvedTrackId, lyrics: current, forceRefresh: true)
            }
        }
    }

    /// Manually fetches lyrics for `trackId` from `source` (or the default source if `nil`),
    /// replacing the currently displayed lyrics live without restarting Spotify.
    func selectManualLyricsSource(
        _ source: LyricsSource?,
        forTrackId trackId: String,
        persistAsDefault: Bool = false
    ) {
        guard !trackId.isEmpty else { return }

        if persistAsDefault, let source {
            UserDefaults.lyricsSource = source
        }

        let targetSource: LyricsSource
        if let source {
            targetSource = source
        } else {
            let configured = UserDefaults.lyricsSource
            targetSource = configured.isReplacingLyrics ? configured : .netease
        }

        let gen = advanceGeneration(for: trackId)
        appleTranslationBridge.clear(ifTrackId: trackId)
        markNativeLiveOverride(forTrackId: trackId)

        DispatchQueue.main.async {
            if let source {
                self.uiState.activeManualLyricsSource[trackId] = source
            } else {
                self.uiState.activeManualLyricsSource.removeValue(forKey: trackId)
            }
            self.uiState.revision &+= 1
        }

        reportStatus(
            .fetchingLyrics(sourceName: targetSource.description),
            forTrackId: trackId,
            allowWhenAlreadyLoaded: true
        )

        workQueue.async { [weak self] in
            guard let self else { return }
            guard self.isGenerationCurrent(gen, trackId: trackId) else { return }

            let resolved = resolveLyricsSearchQuery(trackId: trackId)
            let query = resolved.query

            if targetSource.needsMetadata && (query.title.isEmpty || query.primaryArtist.isEmpty) {
                self.reportStatus(
                    .unavailable(reason: "bilingual_status_no_metadata".localized),
                    forTrackId: trackId
                )
                return
            }

            do {
                let mark = KaraokeLyricsStore.shared.mark()
                guard let dto = try self.fetchDto(from: targetSource, query: query) else {
                    self.reportStatus(
                        .unavailable(reason: String(format: "bilingual_status_lyrics_not_found".localized, targetSource.description)),
                        forTrackId: trackId
                    )
                    return
                }
                guard self.isGenerationCurrent(gen, trackId: trackId) else { return }

                let providerKey = LyricsSourceID(targetSource).description.lowercased()
                let karaoke: KaraokeLyricsDto?
                if let parsed = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId, providerKey: providerKey, since: mark),
                   !parsed.lines.isEmpty {
                    var attributed = parsed
                    if attributed.providerName == nil {
                        attributed.providerName = targetSource.description
                    }
                    karaoke = attributed
                } else {
                    karaoke = KaraokeLyricsDto.lineSynced(
                        from: dto,
                        providerName: dto.providerCredit ?? targetSource.description,
                        allowUnsynced: true
                    )
                }

                guard let finalKaraoke = karaoke, !finalKaraoke.lines.isEmpty else {
                    self.reportStatus(
                        .unavailable(reason: String(format: "bilingual_status_lyrics_not_found".localized, targetSource.description)),
                        forTrackId: trackId
                    )
                    return
                }

                KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: finalKaraoke, forced: true)
                self.markNativeLiveOverride(forTrackId: trackId)
                writeDebugLog("[Bilingual] \(trackId): manual lyrics source switched to \(targetSource.description) (\(finalKaraoke.lines.count) lines)")

                let options = UserDefaults.bilingualLyricsOptions
                if options.effectiveDisplayMode != .originalOnly {
                    self.enrichKaraokeLyricsIfNeeded(
                        trackId: trackId,
                        lyrics: finalKaraoke,
                        sourceHint: targetSource,
                        forceRefresh: true
                    )
                } else {
                    self.reportStatus(.ready(summary: targetSource.description), forTrackId: trackId)
                }
            } catch {
                writeDebugLog("[Bilingual] \(trackId): manual lyrics fetch from \(targetSource.description) failed: \(error)")
                self.reportStatus(
                    .unavailable(reason: String(format: "bilingual_status_lyrics_not_found".localized, targetSource.description)),
                    forTrackId: trackId
                )
            }
        }
    }

    /// Manually selects a translation source for `trackId` (`.auto`, a specific online provider,
    /// or `.appleTranslate`), re-translating live and updating the active lyrics screen.
    func selectManualTranslationSource(
        _ preference: BilingualTranslationSourcePreference,
        forTrackId trackId: String,
        persistAsDefault: Bool = false
    ) {
        guard !trackId.isEmpty else { return }

        var options = UserDefaults.bilingualLyricsOptions
        if persistAsDefault {
            options.preferredTranslationSource = preference
        }
        if options.effectiveDisplayMode == .originalOnly {
            options.setDisplayMode(.bilingual)
        }
        UserDefaults.bilingualLyricsOptions = options

        DispatchQueue.main.async {
            if persistAsDefault {
                self.uiState.preferredTranslationSource = preference
            }
            self.uiState.displayMode = options.effectiveDisplayMode
            self.uiState.activeManualTranslationSource[trackId] = preference
            self.uiState.nativeLiveOverrideTrackIds.insert(trackId)
            self.uiState.revision &+= 1
        }

        guard let current = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId), !current.lines.isEmpty else {
            reportStatus(.unavailable(reason: "bilingual_status_no_lyrics".localized), forTrackId: trackId)
            return
        }

        let targetLang = options.targetLanguage.resolvedCode
        let nonBgLines = current.lines.filter { !$0.isBackground }
        let originalTexts = nonBgLines.map(\.plainText)
        guard !originalTexts.isEmpty else { return }
        let contentHash = BilingualLanguageHelper.lyricsContentHash(originalTexts)
        let gen = advanceGeneration(for: trackId)
        appleTranslationBridge.clear(ifTrackId: trackId)

        switch preference {
        case .auto:
            enrichKaraokeLyricsIfNeeded(trackId: trackId, lyrics: current, forceRefresh: true)

        case .appleTranslate:
            if #available(iOS 18.0, *) {
                // Allow retrying Apple Translate even if previously skipped this session.
                let detected = BilingualLanguageHelper.detectLanguage(of: originalTexts)
                let pairKey = "\(detected ?? "auto")->\(targetLang)"
                lock.lock()
                skippedApplePairs.remove(pairKey)
                lock.unlock()

                reportStatus(.appleTranslating, forTrackId: trackId)
                scheduleAppleTranslationIfEligible(
                    generation: gen,
                    trackId: trackId,
                    contentHash: contentHash,
                    originalTexts: originalTexts,
                    targetLanguage: targetLang,
                    forceApply: true
                )
            } else {
                reportStatus(
                    .unavailable(reason: "bilingual_status_apple_ios18".localized),
                    forTrackId: trackId
                )
            }

        case .netease, .amll, .lrcRed, .liriQo, .unison:
            guard let source = Self.lyricsSource(for: preference) else { return }
            reportStatus(.fetchingTranslation(sourceName: preference.displayName), forTrackId: trackId)
            let primaryTimed = nonBgLines.map { BilingualAlignment.TimedLine(text: $0.plainText, startMs: $0.startMs) }

            workQueue.async { [weak self] in
                guard let self, self.isGenerationCurrent(gen, trackId: trackId) else { return }
                let resolved = resolveLyricsSearchQuery(trackId: trackId)
                let query = resolved.query

                if source.needsMetadata && (query.title.isEmpty || query.primaryArtist.isEmpty) {
                    self.reportStatus(
                        .unavailable(reason: "bilingual_status_no_metadata".localized),
                        forTrackId: trackId
                    )
                    return
                }

                do {
                    guard let dto = try self.fetchDto(from: source, query: query),
                          let tr = dto.translation else {
                        self.reportStatus(
                            .unavailable(reason: String(format: "bilingual_status_translation_not_found".localized, preference.displayName)),
                            forTrackId: trackId
                        )
                        return
                    }
                    guard self.isGenerationCurrent(gen, trackId: trackId) else { return }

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
                        self.reportStatus(
                            .unavailable(reason: String(format: "bilingual_status_translation_not_found".localized, preference.displayName)),
                            forTrackId: trackId
                        )
                        return
                    }

                    let flatLines = aligned.translations.map { $0 ?? "" }
                    guard let verified = LyricsTranslationVerification.verified(
                        LyricsTranslationDto(languageCode: tr.languageCode, lines: flatLines),
                        originalLines: originalTexts
                    ) else {
                        self.reportStatus(
                            .unavailable(reason: String(format: "bilingual_status_translation_not_found".localized, preference.displayName)),
                            forTrackId: trackId
                        )
                        return
                    }

                    let mappedLines = verified.lines.map { $0.isEmpty ? nil : $0 }
                    let providerName = dto.providerCredit ?? source.description
                    BilingualTranslationCache.shared.save(
                        contentHash: contentHash,
                        targetLanguage: targetLang,
                        origin: .user,
                        providerName: providerName,
                        lines: mappedLines
                    )
                    self.applyAndPublish(
                        trackId: trackId,
                        generation: gen,
                        contentHash: contentHash,
                        translations: mappedLines,
                        languageCode: verified.languageCode,
                        origin: .user,
                        providerName: providerName,
                        forceApply: true
                    )
                    self.reportStatus(.ready(summary: providerName), forTrackId: trackId)
                } catch {
                    writeDebugLog("[Bilingual] \(trackId): manual translation fetch from \(source.description) failed: \(error)")
                    self.reportStatus(
                        .unavailable(reason: String(format: "bilingual_status_translation_not_found".localized, preference.displayName)),
                        forTrackId: trackId
                    )
                }
            }
        }
    }

    // MARK: - Lifecycle

    func invalidateForSettingsChange() {
        lock.lock()
        generation &+= 1
        inFlightKeys.removeAll()
        prefetchInFlightKeys.removeAll()
        skippedApplePairs.removeAll()
        lock.unlock()
        appleTranslationBridge.clear()
        BilingualTranslationCache.shared.pruneToCurrentLimit()
        syncStateFromUserDefaults()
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
            reportStatus(.idle)
        }
    }

    private func advanceGeneration(for trackId: String) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        activeTrackId = trackId
        generation &+= 1
        inFlightKeys = inFlightKeys.filter { !$0.hasPrefix("\(trackId)|") }
        return generation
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
        guard options.effectiveDisplayMode != .originalOnly else { return nil }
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

    // MARK: - Asynchronous enrichment for Channel B & Native Live Overlay

    /// Enriches a published `KaraokeLyricsDto` with bilingual translations asynchronously.
    /// Never blocks the caller or modifies existing word/line timing.
    func enrichKaraokeLyricsIfNeeded(
        trackId: String,
        lyrics: KaraokeLyricsDto,
        sourceHint: LyricsSource? = nil,
        forceRefresh: Bool = false
    ) {
        let options = UserDefaults.bilingualLyricsOptions
        guard options.effectiveDisplayMode != .originalOnly, !trackId.isEmpty, !lyrics.lines.isEmpty else { return }

        let targetLang = options.targetLanguage.resolvedCode
        let nonBgLines = lyrics.lines.filter { !$0.isBackground }
        let originalTexts = nonBgLines.map(\.plainText)
        guard !originalTexts.isEmpty else { return }

        let contentHash = BilingualLanguageHelper.lyricsContentHash(originalTexts)
        let preferredSource = options.preferredTranslationSource

        // 1. Already has a target-language translation (unless user explicitly requested a refresh or forced Apple Translate).
        if !forceRefresh,
           preferredSource != .appleTranslate,
           lyrics.hasTranslations,
           let existingLang = lyrics.translationLanguage,
           BilingualLanguageHelper.matchesTarget(candidateLanguage: existingLang, targetCode: targetLang) {
            let existingLines = nonBgLines.map(\.translation)
            let credit = lyrics.translationProviderName ?? lyrics.providerName ?? "Provider"
            BilingualTranslationCache.shared.save(
                contentHash: contentHash,
                targetLanguage: targetLang,
                origin: lyrics.translationOrigin ?? .provider,
                providerName: credit,
                lines: existingLines
            )
            clearLyricsFetchingStatus(forTrackId: trackId)
            return
        }

        // 2. Skip when original lyrics are already in the user's target language.
        guard BilingualLanguageHelper.needsTranslation(lines: originalTexts, targetCode: targetLang) else {
            clearLyricsFetchingStatus(forTrackId: trackId)
            return
        }

        let gen = currentGeneration(for: trackId)

        // 3. Instant local cache hit (<10ms, zero network) when not forcing a different translation source.
        if !forceRefresh,
           preferredSource == .auto,
           let cached = BilingualTranslationCache.shared.lookup(contentHash: contentHash, targetLanguage: targetLang),
           cached.lines.count == nonBgLines.count {
            applyAndPublish(
                trackId: trackId,
                generation: gen,
                contentHash: contentHash,
                translations: cached.lines,
                languageCode: cached.targetLanguage,
                origin: cached.origin,
                providerName: cached.providerName,
                forceApply: false
            )
            clearLyricsFetchingStatus(forTrackId: trackId)
            return
        }

        // If user set default preferred translation source to Apple Translate, go directly there on iOS 18+.
        if preferredSource == .appleTranslate {
            if #available(iOS 18.0, *) {
                reportStatus(.appleTranslating, forTrackId: trackId)
                scheduleAppleTranslationIfEligible(
                    generation: gen,
                    trackId: trackId,
                    contentHash: contentHash,
                    originalTexts: originalTexts,
                    targetLanguage: targetLang,
                    forceApply: forceRefresh
                )
            }
            return
        }

        let flightKey = "\(trackId)|\(contentHash)|\(targetLang)"
        lock.lock()
        if !forceRefresh {
            guard inFlightKeys.insert(flightKey).inserted else {
                lock.unlock()
                return
            }
        } else {
            inFlightKeys.insert(flightKey)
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
            let shouldTryCrossSource = options.crossSourceLookup || preferredSource != .auto
            if shouldTryCrossSource,
               (forceRefresh || !BilingualTranslationCache.shared.isRecentlyMissed(contentHash: contentHash, targetLanguage: targetLang)) {
                let statusHint = preferredSource == .auto ? nil : preferredSource.displayName
                self.reportStatus(.fetchingTranslation(sourceName: statusHint), forTrackId: trackId)

                if let crossHit = self.fetchCrossSourceTranslation(
                    trackId: trackId,
                    generation: gen,
                    primaryTimed: primaryTimed,
                    primaryTexts: originalTexts,
                    targetLanguage: targetLang,
                    excludingSource: forceRefresh ? nil : sourceHint,
                    preferredSource: Self.lyricsSource(for: preferredSource)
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
                        providerName: crossHit.providerName,
                        forceApply: forceRefresh
                    )
                    self.reportStatus(.ready(summary: crossHit.providerName), forTrackId: trackId)
                    return
                }
            }

            guard self.isGenerationCurrent(gen, trackId: trackId) else { return }

            // 5. System on-device Apple Translation fallback (iOS 18+).
            if options.systemTranslationFallback {
                if #available(iOS 18.0, *) {
                    self.reportStatus(.appleTranslating, forTrackId: trackId)
                    self.scheduleAppleTranslationIfEligible(
                        generation: gen,
                        trackId: trackId,
                        contentHash: contentHash,
                        originalTexts: originalTexts,
                        targetLanguage: targetLang,
                        forceApply: forceRefresh
                    )
                    return
                }
            }

            self.reportStatus(.idle, forTrackId: trackId)
        }
    }

    // MARK: - Silent background translation prefetch & offline download enrichment

    private func effectivePrefetchLimit(options: BilingualLyricsOptions) -> Int {
        switch options.prefetchCount {
        case .followLyrics:
            let cascade = UserDefaults.lyricsCascade
            if cascade.enabled {
                return CascadePrefetchPlanner.windowSize(for: cascade.prefetchPreset)
            }
            return 2
        default:
            return max(0, options.prefetchCount.rawValue)
        }
    }

    /// Silently pre-warms `BilingualTranslationCache` for an upcoming track in the playback queue.
    /// Never emits UI status banners and never invokes foreground Apple Translate.
    func prefetchTranslationIfNeeded(
        trackId: String,
        lyrics: KaraokeLyricsDto,
        queueRank: Int,
        sourceHint: LyricsSource? = nil
    ) {
        let options = UserDefaults.bilingualLyricsOptions
        guard options.effectiveDisplayMode != .originalOnly,
              options.cacheLimit != .off,
              !trackId.isEmpty,
              !lyrics.lines.isEmpty else {
            return
        }

        let maxPrefetch = effectivePrefetchLimit(options: options)
        guard queueRank >= 1, queueRank <= maxPrefetch else { return }

        let targetLang = options.targetLanguage.resolvedCode
        let nonBgLines = lyrics.lines.filter { !$0.isBackground }
        let originalTexts = nonBgLines.map(\.plainText)
        guard !originalTexts.isEmpty else { return }

        let contentHash = BilingualLanguageHelper.lyricsContentHash(originalTexts)

        // If the prefetched lyrics already contain a matching target-language translation, warm the cache directly.
        if lyrics.hasTranslations,
           let existingLang = lyrics.translationLanguage,
           BilingualLanguageHelper.matchesTarget(candidateLanguage: existingLang, targetCode: targetLang) {
            let existingLines = nonBgLines.map(\.translation)
            let credit = lyrics.translationProviderName ?? lyrics.providerName ?? "Provider"
            BilingualTranslationCache.shared.save(
                contentHash: contentHash,
                targetLanguage: targetLang,
                origin: lyrics.translationOrigin ?? .provider,
                providerName: credit,
                lines: existingLines
            )
            return
        }

        guard BilingualLanguageHelper.needsTranslation(lines: originalTexts, targetCode: targetLang) else {
            return
        }

        if BilingualTranslationCache.shared.lookup(contentHash: contentHash, targetLanguage: targetLang) != nil {
            return
        }
        if BilingualTranslationCache.shared.isRecentlyMissed(contentHash: contentHash, targetLanguage: targetLang) {
            return
        }

        let preferred = options.preferredTranslationSource
        guard preferred != .appleTranslate else { return }
        guard options.crossSourceLookup || preferred != .auto else { return }

        let key = "\(trackId)|\(contentHash)|\(targetLang)"
        lock.lock()
        let inserted = prefetchInFlightKeys.insert(key).inserted
        lock.unlock()
        guard inserted else { return }

        let primaryTimed = nonBgLines.map { BilingualAlignment.TimedLine(text: $0.plainText, startMs: $0.startMs) }

        prefetchQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.prefetchInFlightKeys.remove(key)
                self.lock.unlock()
            }

            // Skip if the track already became the playing track or dropped out of the prefetch window.
            if KaraokePlaybackTracker.shared.currentTrackId() == trackId { return }
            if let currentRank = CascadePrefetchCenter.shared.prefetchRank(for: trackId),
               currentRank > self.effectivePrefetchLimit(options: UserDefaults.bilingualLyricsOptions) {
                return
            }

            let resolved = resolveLyricsSearchQuery(trackId: trackId)
            if let hit = self.fetchCrossSourceTranslationForQuery(
                trackId: trackId,
                query: resolved.query,
                primaryTimed: primaryTimed,
                primaryTexts: originalTexts,
                targetLanguage: targetLang,
                excludingSource: sourceHint,
                preferredSource: Self.lyricsSource(for: preferred),
                isCancelled: { KaraokePlaybackTracker.shared.currentTrackId() == trackId }
            ) {
                BilingualTranslationCache.shared.save(
                    contentHash: contentHash,
                    targetLanguage: hit.languageCode,
                    origin: .crossSource,
                    providerName: hit.providerName,
                    lines: hit.lines
                )
                writeDebugLog("[Bilingual] prefetch warmed \(trackId) (rank \(queueRank)) from \(hit.providerName)")
            }
        }
    }

    /// Synchronously resolves a verified target-language translation for an offline song download
    /// (checking local cache first, then cross-source human providers). Never mutates live UI state.
    func fetchTranslationSynchronouslyForOffline(
        query: LyricsSearchQuery,
        primaryLines: [LyricsLineDto],
        targetLanguage: String,
        excludingSource: LyricsSource?,
        isCancelled: @escaping () -> Bool = { false }
    ) -> (translation: LyricsTranslationDto, providerName: String)? {
        let options = UserDefaults.bilingualLyricsOptions
        guard options.effectiveDisplayMode != .originalOnly else { return nil }
        let primaryTexts = primaryLines.map(\.content)
        guard !primaryTexts.isEmpty,
              BilingualLanguageHelper.needsTranslation(lines: primaryTexts, targetCode: targetLanguage) else {
            return nil
        }

        let contentHash = BilingualLanguageHelper.lyricsContentHash(primaryTexts)
        if let cached = BilingualTranslationCache.shared.lookup(contentHash: contentHash, targetLanguage: targetLanguage),
           cached.lines.count == primaryLines.count {
            let dto = LyricsTranslationDto(
                languageCode: cached.targetLanguage,
                lines: cached.lines.map { $0 ?? "" }
            )
            return (dto, cached.providerName)
        }

        let preferred = options.preferredTranslationSource
        guard preferred != .appleTranslate else { return nil }
        guard options.crossSourceLookup || preferred != .auto else { return nil }
        guard !isCancelled() else { return nil }

        let primaryTimed = primaryLines.map { BilingualAlignment.TimedLine(text: $0.content, startMs: $0.offsetMs) }
        guard let hit = fetchCrossSourceTranslationForQuery(
            trackId: query.spotifyTrackId,
            query: query,
            primaryTimed: primaryTimed,
            primaryTexts: primaryTexts,
            targetLanguage: targetLanguage,
            excludingSource: excludingSource,
            preferredSource: Self.lyricsSource(for: preferred),
            isCancelled: isCancelled
        ) else {
            return nil
        }

        BilingualTranslationCache.shared.save(
            contentHash: contentHash,
            targetLanguage: hit.languageCode,
            origin: .crossSource,
            providerName: hit.providerName,
            lines: hit.lines
        )
        let dto = LyricsTranslationDto(
            languageCode: hit.languageCode,
            lines: hit.lines.map { $0 ?? "" }
        )
        return (dto, hit.providerName)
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
        excludingSource: LyricsSource?,
        preferredSource: LyricsSource?
    ) -> CrossSourceHit? {
        let resolved = resolveLyricsSearchQuery(trackId: trackId)
        return fetchCrossSourceTranslationForQuery(
            trackId: trackId,
            query: resolved.query,
            primaryTimed: primaryTimed,
            primaryTexts: primaryTexts,
            targetLanguage: targetLanguage,
            excludingSource: excludingSource,
            preferredSource: preferredSource,
            isCancelled: { [weak self] in
                guard let self else { return true }
                return !self.isGenerationCurrent(gen, trackId: trackId)
            }
        )
    }

    private func fetchCrossSourceTranslationForQuery(
        trackId: String,
        query: LyricsSearchQuery,
        primaryTimed: [BilingualAlignment.TimedLine],
        primaryTexts: [String],
        targetLanguage: String,
        excludingSource: LyricsSource?,
        preferredSource: LyricsSource?,
        isCancelled: @escaping () -> Bool
    ) -> CrossSourceHit? {
        // Translation-capable providers ordered by coverage & speed for bilingual lyrics.
        var providers: [LyricsSource] = []
        let targetIsChinese = BilingualLanguageHelper.canonicalCode(targetLanguage).hasPrefix("zh")
        if targetIsChinese {
            providers = [.netease, .amll, .lrcRed, .liriQo, .unison]
        } else {
            providers = [.amll, .lrcRed, .unison, .liriQo, .netease]
        }
        if let preferredSource {
            providers.removeAll { $0 == preferredSource }
            providers.insert(preferredSource, at: 0)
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
                guard let self, !isCancelled() else { return }

                resultLock.lock()
                let alreadyWon = winner != nil
                resultLock.unlock()
                if alreadyWon { return }

                do {
                    guard let dto = try self.fetchDto(from: source, query: query) else {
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

        if finalWinner == nil && !hadTransient && !isCancelled() {
            let contentHash = BilingualLanguageHelper.lyricsContentHash(primaryTexts)
            BilingualTranslationCache.shared.recordDefinitiveMiss(
                contentHash: contentHash,
                targetLanguage: targetLanguage
            )
        }

        return finalWinner
    }

    private func fetchDto(from source: LyricsSource, query: LyricsSearchQuery) throws -> LyricsDto? {
        let options = UserDefaults.lyricsOptions.downloadOptions
        let repo: LyricsRepository
        switch source {
        case .genius: repo = GeniusLyricsRepository()
        case .lrclib: repo = LrclibLyricsRepository.shared
        case .petit: repo = PetitLyricsRepository()
        case .spicylyrics: repo = SpicyLyricsRepository.shared
        case .lrcRed: repo = LrcRedLyricsRepository.shared
        case .liriQo: repo = LiriQoLyricsRepository.shared
        case .unison: repo = UnisonLyricsRepository.shared
        case .amll: repo = AmllLyricsRepository.shared
        case .netease: repo = NeteaseLyricsRepository.shared
        case .lrcmux: repo = LrcmuxLyricsRepository.shared
        case .kugou: repo = KugouLyricsRepository.shared
        case .notReplaced: return nil
        }
        return try repo.getLyrics(query, options: options)
    }

    private static func lyricsSource(for pref: BilingualTranslationSourcePreference) -> LyricsSource? {
        switch pref {
        case .netease: return .netease
        case .amll: return .amll
        case .lrcRed: return .lrcRed
        case .liriQo: return .liriQo
        case .unison: return .unison
        case .auto, .appleTranslate: return nil
        }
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
        targetLanguage: String,
        forceApply: Bool = false
    ) {
        let detectedSource = BilingualLanguageHelper.detectLanguage(of: originalTexts)
        let pairKey = "\(detectedSource ?? "auto")->\(targetLanguage)"

        if !forceApply {
            lock.lock()
            let isSkipped = skippedApplePairs.contains(pairKey)
            lock.unlock()
            if isSkipped {
                reportStatus(.idle, forTrackId: trackId)
                return
            }
        }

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
        guard !uniqueLines.isEmpty else {
            reportStatus(.idle, forTrackId: trackId)
            return
        }

        let job = AppleTranslationJob(
            generation: gen,
            trackId: trackId,
            contentHash: contentHash,
            sourceLanguage: detectedSource,
            targetLanguage: targetLanguage,
            uniqueLines: uniqueLines,
            lineToUniqueIndex: mapping,
            forceApply: forceApply
        )
        appleTranslationBridge.schedule(job)
    }

    func completeAppleTranslation(
        job: AppleTranslationJob,
        translatedByUniqueIndex: [Int: String]
    ) {
        appleTranslationBridge.clear(ifTrackId: job.trackId)
        guard !translatedByUniqueIndex.isEmpty else {
            reportStatus(.idle, forTrackId: job.trackId)
            return
        }

        let expanded: [String?] = job.lineToUniqueIndex.map { uniqueIdx in
            guard let uniqueIdx, let text = translatedByUniqueIndex[uniqueIdx] else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard expanded.contains(where: { $0 != nil }) else {
            reportStatus(.idle, forTrackId: job.trackId)
            return
        }

        let origin: LyricsTranslationOrigin = job.forceApply ? .user : .machine
        BilingualTranslationCache.shared.save(
            contentHash: job.contentHash,
            targetLanguage: job.targetLanguage,
            origin: origin,
            providerName: "Apple Translate",
            lines: expanded
        )

        applyAndPublish(
            trackId: job.trackId,
            generation: job.generation,
            contentHash: job.contentHash,
            translations: expanded,
            languageCode: job.targetLanguage,
            origin: origin,
            providerName: "Apple Translate",
            forceApply: job.forceApply
        )
        reportStatus(.ready(summary: "bilingual_tr_source_apple".localized), forTrackId: job.trackId)
        writeDebugLog("[Bilingual] \(job.trackId): Apple Translate completed (\(translatedByUniqueIndex.count) unique lines -> \(expanded.count) lyric lines)")
    }

    func recordAppleTranslationUnavailable(job: AppleTranslationJob, reason: String) {
        let pairKey = "\(job.sourceLanguage ?? "auto")->\(job.targetLanguage)"
        lock.lock()
        skippedApplePairs.insert(pairKey)
        lock.unlock()
        appleTranslationBridge.clear(ifTrackId: job.trackId)
        if job.forceApply {
            reportStatus(.unavailable(reason: "bilingual_status_apple_unavailable".localized), forTrackId: job.trackId)
        } else {
            reportStatus(.idle, forTrackId: job.trackId)
        }
        writeDebugLog("[Bilingual] \(job.trackId): Apple Translate skipped for \(pairKey): \(reason)")
    }

    // MARK: - Publish to live Channel B store & Native Live Overlay

    private func applyAndPublish(
        trackId: String,
        generation gen: UInt64,
        contentHash: String,
        translations: [String?],
        languageCode: String,
        origin: LyricsTranslationOrigin,
        providerName: String,
        forceApply: Bool
    ) {
        guard isGenerationCurrent(gen, trackId: trackId) else { return }
        guard let current = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) else { return }

        // Verify the lyrics in the store still match the contentHash we translated for (zero stale overwrite).
        let currentTexts = current.lines.filter { !$0.isBackground }.map(\.plainText)
        guard BilingualLanguageHelper.lyricsContentHash(currentTexts) == contentHash else { return }

        // Never downgrade a higher-priority translation already on screen unless user explicitly forced it.
        if !forceApply,
           current.hasTranslations,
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
        KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: enriched, forced: forceApply)
        // Enable the live overlay on Spotify's native lyrics page so asynchronously fetched translations
        // appear immediately without reopening the page.
        markNativeLiveOverride(forTrackId: trackId)
    }
}
