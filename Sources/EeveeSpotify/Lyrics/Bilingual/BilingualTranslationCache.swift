import Foundation

/// Persistent local cache for bilingual lyric translations + per-provider circuit breaker (§6.2 & §12).
/// Keys include `(lyricsContentHash, targetLanguage, schemaVersion)` so editing original lyrics or changing
/// target language automatically invalidates stale entries.
final class BilingualTranslationCache {
    static let shared = BilingualTranslationCache()

    static let schemaVersion = 1
    static let positiveTTL: TimeInterval = 30 * 86_400     // 30 days (§12)
    static let negativeTTL: TimeInterval = 6 * 3_600       // 6 hours (§12)
    static let maxDiskEntries = 500
    static let maxMemoryEntries = 100

    struct CachedTranslation: Codable, Equatable {
        let schemaVersion: Int
        let contentHash: String
        let targetLanguage: String
        let origin: LyricsTranslationOrigin
        let providerName: String
        /// Aligned line-by-line translations (same length as the non-background original lines).
        let lines: [String?]
        let cachedAt: Date
    }

    private let directory: URL
    private let lock = NSLock()
    private var memoryCache: [String: CachedTranslation] = [:]
    private var memoryOrder: [String] = []
    /// In-memory negative cache for definitive misses (never persisted long-term, never set for transient errors).
    private var negativeCache: [String: Date] = [:]
    private let now: () -> Date
    private var maxDiskEntriesProvider: () -> Int

    /// Default cache directory inside `Library/Caches` so Spotify's storage meter, Clear Cache,
    /// Eevee's Reset Caches, and iOS cache eviction all account for bilingual translation files.
    static var defaultCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EeveeSpotify/BilingualCache", isDirectory: true)
    }

    init(
        directory: URL = BilingualTranslationCache.defaultCacheDirectory,
        now: @escaping () -> Date = Date.init,
        maxDiskEntriesProvider: @escaping () -> Int = { BilingualTranslationCache.maxDiskEntries }
    ) {
        self.directory = directory
        self.now = now
        self.maxDiskEntriesProvider = maxDiskEntriesProvider
        if directory == Self.defaultCacheDirectory {
            Self.migrateLegacyDirectoryIfNeeded(to: directory)
        }
    }

    /// Configures a dynamic provider for the maximum number of cached entries retained on disk.
    func configureMaxDiskEntriesProvider(_ provider: @escaping () -> Int) {
        lock.lock()
        maxDiskEntriesProvider = provider
        lock.unlock()
        pruneToCurrentLimit()
    }

    private func currentMaxDiskEntries() -> Int {
        lock.lock()
        let provider = maxDiskEntriesProvider
        lock.unlock()
        return max(0, provider())
    }

    private static func migrateLegacyDirectoryIfNeeded(to target: URL) {
        let fm = FileManager.default
        let legacy = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EeveeSpotify/BilingualCache", isDirectory: true)
        guard legacy != target, fm.fileExists(atPath: legacy.path) else { return }
        if !fm.fileExists(atPath: target.path) {
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.moveItem(at: legacy, to: target)) == nil {
                try? fm.removeItem(at: legacy)
            }
        } else {
            try? fm.removeItem(at: legacy)
        }
    }

    static func cacheKey(contentHash: String, targetLanguage: String) -> String {
        let lang = BilingualLanguageHelper.canonicalCode(targetLanguage)
            .replacingOccurrences(of: "/", with: "_")
        return "v\(schemaVersion)-\(contentHash)-\(lang)"
    }

    func lookup(contentHash: String, targetLanguage: String) -> CachedTranslation? {
        let key = Self.cacheKey(contentHash: contentHash, targetLanguage: targetLanguage)
        let currentTime = now()

        lock.lock()
        if let mem = memoryCache[key] {
            if currentTime.timeIntervalSince(mem.cachedAt) <= Self.positiveTTL,
               mem.schemaVersion == Self.schemaVersion {
                touchMemoryLocked(key)
                lock.unlock()
                return mem
            } else {
                memoryCache[key] = nil
                memoryOrder.removeAll { $0 == key }
            }
        }
        lock.unlock()

        guard currentMaxDiskEntries() > 0 else { return nil }

        let fileURL = directory.appendingPathComponent("\(key).json", isDirectory: false)
        guard let data = try? Data(contentsOf: fileURL),
              let entry = try? JSONDecoder().decode(CachedTranslation.self, from: data) else {
            return nil
        }
        guard entry.schemaVersion == Self.schemaVersion,
              currentTime.timeIntervalSince(entry.cachedAt) <= Self.positiveTTL else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }

        lock.lock()
        storeMemoryLocked(entry, key: key)
        lock.unlock()
        return entry
    }

    func save(
        contentHash: String,
        targetLanguage: String,
        origin: LyricsTranslationOrigin,
        providerName: String,
        lines: [String?]
    ) {
        guard lines.contains(where: { !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }) else {
            return
        }
        let key = Self.cacheKey(contentHash: contentHash, targetLanguage: targetLanguage)
        let entry = CachedTranslation(
            schemaVersion: Self.schemaVersion,
            contentHash: contentHash,
            targetLanguage: BilingualLanguageHelper.canonicalCode(targetLanguage),
            origin: origin,
            providerName: providerName,
            lines: lines,
            cachedAt: now()
        )

        lock.lock()
        // Never downgrade a higher-priority cached translation (e.g. provider/crossSource) to machine translation.
        if let existing = memoryCache[key],
           existing.origin.priority > origin.priority,
           now().timeIntervalSince(existing.cachedAt) <= Self.positiveTTL {
            lock.unlock()
            return
        }
        negativeCache[key] = nil
        storeMemoryLocked(entry, key: key)
        lock.unlock()

        let limit = currentMaxDiskEntries()
        guard limit > 0 else {
            pruneToCurrentLimit()
            return
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entry)
            let fileURL = directory.appendingPathComponent("\(key).json", isDirectory: false)
            try data.write(to: fileURL, options: .atomic)
            pruneDiskIfNeeded(maxEntries: limit)
        } catch {
            // Disk cache failure is non-fatal; memory cache still holds the entry.
        }
    }

    func recordDefinitiveMiss(contentHash: String, targetLanguage: String) {
        let key = Self.cacheKey(contentHash: contentHash, targetLanguage: targetLanguage)
        lock.lock()
        negativeCache[key] = now()
        lock.unlock()
    }

    func isRecentlyMissed(contentHash: String, targetLanguage: String) -> Bool {
        let key = Self.cacheKey(contentHash: contentHash, targetLanguage: targetLanguage)
        let currentTime = now()
        lock.lock()
        defer { lock.unlock() }
        guard let missedAt = negativeCache[key] else { return false }
        if currentTime.timeIntervalSince(missedAt) <= Self.negativeTTL {
            return true
        }
        negativeCache[key] = nil
        return false
    }

    func clearAll() {
        lock.lock()
        memoryCache = [:]
        memoryOrder = []
        negativeCache = [:]
        lock.unlock()

        try? FileManager.default.removeItem(at: directory)
    }

    func cachedDiskCount() -> Int {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return 0
        }
        return items.filter { $0.hasSuffix(".json") }.count
    }

    func cachedDiskBytes() -> Int {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return 0 }
        return urls.reduce(0) { sum, url in
            guard url.pathExtension == "json" else { return sum }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + size
        }
    }

    func pruneToCurrentLimit() {
        let limit = currentMaxDiskEntries()
        if limit <= 0 {
            try? FileManager.default.removeItem(at: directory)
            return
        }
        pruneDiskIfNeeded(maxEntries: limit)
    }

    // MARK: - Private helpers

    private func touchMemoryLocked(_ key: String) {
        memoryOrder.removeAll { $0 == key }
        memoryOrder.append(key)
    }

    private func storeMemoryLocked(_ entry: CachedTranslation, key: String) {
        memoryCache[key] = entry
        touchMemoryLocked(key)
        while memoryOrder.count > Self.maxMemoryEntries {
            let oldest = memoryOrder.removeFirst()
            memoryCache[oldest] = nil
        }
    }

    private func pruneDiskIfNeeded(maxEntries: Int) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        let jsonFiles = urls.filter { $0.pathExtension == "json" }
        guard jsonFiles.count > maxEntries else { return }

        let sorted = jsonFiles.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        let excess = jsonFiles.count - maxEntries
        for file in sorted.prefix(excess) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// Independent per-provider circuit breaker (§6.2):
/// After `failureThreshold` (default 3) consecutive transient failures, pauses that provider for `cooldown`
/// (default 60s), then permits a single half-open probe. One failing provider never blocks others.
final class BilingualProviderCircuitBreaker {
    struct State {
        var consecutiveFailures: Int = 0
        var openUntil: Date?
    }

    private let lock = NSLock()
    private var states: [String: State] = [:]
    private let failureThreshold: Int
    private let cooldown: TimeInterval
    private let now: () -> Date

    init(
        failureThreshold: Int = 3,
        cooldown: TimeInterval = 60,
        now: @escaping () -> Date = Date.init
    ) {
        self.failureThreshold = failureThreshold
        self.cooldown = cooldown
        self.now = now
    }

    /// Returns true if the provider may be queried right now (closed or half-open probe).
    func allowsRequest(provider: String) -> Bool {
        let currentTime = now()
        lock.lock()
        defer { lock.unlock() }
        guard let openUntil = states[provider]?.openUntil else { return true }
        if currentTime >= openUntil {
            // Half-open: let one probe through and clear openUntil; if it fails, it re-opens immediately.
            states[provider]?.openUntil = nil
            return true
        }
        return false
    }

    func recordSuccess(provider: String) {
        lock.lock()
        states[provider] = State()
        lock.unlock()
    }

    func recordTransientFailure(provider: String) {
        let currentTime = now()
        lock.lock()
        var state = states[provider] ?? State()
        state.consecutiveFailures += 1
        if state.consecutiveFailures >= failureThreshold {
            state.openUntil = currentTime.addingTimeInterval(cooldown)
        }
        states[provider] = state
        lock.unlock()
    }

    func reset() {
        lock.lock()
        states = [:]
        lock.unlock()
    }
}
