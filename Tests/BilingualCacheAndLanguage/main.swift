import Foundation

extension String { var localized: String { self } }

var failures = 0
func check(_ condition: Bool, _ message: String) {
    if condition {
        print("ok  ", message)
    } else {
        print("FAIL", message)
        failures += 1
    }
}

// MARK: - 1. Language detection & target matching

check(BilingualLanguageHelper.detectLanguage(of: ["梦ならばどれほどよかったでしょう", "未だにあなたのことを夢にみる"]) == "ja",
      "detected Japanese via kana+kanji")
check(BilingualLanguageHelper.detectLanguage(of: ["사랑을 했다 우리가 만나", "지우지 못할 추억이 됐다"]) == "ko",
      "detected Korean via Hangul")
check(BilingualLanguageHelper.detectLanguage(of: ["这世界那么多人", "多幸运我有个我们", "这悠长命运中的晨昏"]) == "zh-Hans",
      "detected Simplified Chinese")
check(BilingualLanguageHelper.detectLanguage(of: ["這世界那麼多人", "多幸運我有個我們", "這悠長命運中的晨昏"]) == "zh-Hant",
      "detected Traditional Chinese")
check(BilingualLanguageHelper.detectLanguage(of: ["Hello darkness my old friend", "I've come to talk with you again"]) == "en",
      "detected English")

check(!BilingualLanguageHelper.needsTranslation(lines: ["这世界那么多人", "多幸运我有个我们"], targetCode: "zh-Hans"),
      "Chinese song skipped when target is zh-Hans")
check(BilingualLanguageHelper.needsTranslation(lines: ["Hello darkness my old friend", "I've come to talk with you again"], targetCode: "zh-Hans"),
      "English song needs translation when target is zh-Hans")
check(!BilingualLanguageHelper.needsTranslation(lines: ["Hello darkness my old friend", "I've come to talk with you again"], targetCode: "en"),
      "English song skipped when target is en")

check(BilingualLanguageHelper.matchesTarget(candidateLanguage: "zh-CN", targetCode: "zh-Hans"),
      "zh-CN satisfies zh-Hans")
check(BilingualLanguageHelper.matchesTarget(candidateLanguage: "zh-TW", targetCode: "zh-Hant"),
      "zh-TW satisfies zh-Hant")
check(!BilingualLanguageHelper.matchesTarget(candidateLanguage: "en", targetCode: "zh-Hans"),
      "en does not satisfy zh-Hans")

// Content hash determinism & invalidation
let h1 = BilingualLanguageHelper.lyricsContentHash(["Hello world", "♪", "Second line"])
let h2 = BilingualLanguageHelper.lyricsContentHash(["  Hello world  ", "", "Second line"])
let h3 = BilingualLanguageHelper.lyricsContentHash(["Hello world", "Modified line"])
check(h1 == h2, "content hash ignores blank/note lines and surrounding whitespace")
check(h1 != h3, "content hash changes when lyrics text changes")

// MARK: - 2. Persistent cache (save, reload, TTL, priority, negative cache, clear)

let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("eevee-bilingual-test-\(UUID().uuidString)", isDirectory: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

var fakeNow = Date(timeIntervalSince1970: 1_700_000_000)
let cache1 = BilingualTranslationCache(directory: tempDir, now: { fakeNow })

cache1.save(
    contentHash: h1,
    targetLanguage: "zh-Hans",
    origin: .machine,
    providerName: "Apple Translate",
    lines: ["你好世界", nil, "第二行"]
)
let hit1 = cache1.lookup(contentHash: h1, targetLanguage: "zh-Hans")
check(hit1?.lines == ["你好世界", nil, "第二行"] && hit1?.origin == .machine, "memory cache hit")

// New cache instance reads from disk
let cache2 = BilingualTranslationCache(directory: tempDir, now: { fakeNow })
let diskHit = cache2.lookup(contentHash: h1, targetLanguage: "zh-Hans")
check(diskHit?.lines == ["你好世界", nil, "第二行"] && diskHit?.providerName == "Apple Translate", "disk persistence across instances")

// Higher-priority provider translation upgrades machine translation
cache2.save(
    contentHash: h1,
    targetLanguage: "zh-Hans",
    origin: .provider,
    providerName: "NetEase",
    lines: ["世界你好", nil, "次行"]
)
check(cache2.lookup(contentHash: h1, targetLanguage: "zh-Hans")?.providerName == "NetEase",
      "provider translation upgrades machine translation")

// Machine translation must NOT downgrade an existing provider translation
cache2.save(
    contentHash: h1,
    targetLanguage: "zh-Hans",
    origin: .machine,
    providerName: "Apple Translate",
    lines: ["机器译文", nil, "机器次行"]
)
check(cache2.lookup(contentHash: h1, targetLanguage: "zh-Hans")?.providerName == "NetEase",
      "machine translation did not downgrade provider translation")

// 30-day TTL expiration
fakeNow = fakeNow.addingTimeInterval(31 * 86_400)
check(cache2.lookup(contentHash: h1, targetLanguage: "zh-Hans") == nil,
      "expired positive cache (>30d) evicted")

// 6-hour negative cache TTL
cache2.recordDefinitiveMiss(contentHash: h3, targetLanguage: "zh-Hans")
check(cache2.isRecentlyMissed(contentHash: h3, targetLanguage: "zh-Hans"), "negative cache active")
fakeNow = fakeNow.addingTimeInterval(7 * 3_600)
check(!cache2.isRecentlyMissed(contentHash: h3, targetLanguage: "zh-Hans"), "negative cache expired after 6h")

cache2.clearAll()
check(cache2.cachedDiskCount() == 0, "clearAll removes cached files")

// MARK: - 3. Per-provider circuit breaker (§6.2: 3 consecutive failures -> 60s open -> half-open probe)

var breakerNow = Date(timeIntervalSince1970: 1_700_000_000)
let breaker = BilingualProviderCircuitBreaker(failureThreshold: 3, cooldown: 60, now: { breakerNow })
check(breaker.allowsRequest(provider: "NetEase"), "closed initially")
breaker.recordTransientFailure(provider: "NetEase")
breaker.recordTransientFailure(provider: "NetEase")
check(breaker.allowsRequest(provider: "NetEase"), "still closed after 2 failures")
breaker.recordTransientFailure(provider: "NetEase")
check(!breaker.allowsRequest(provider: "NetEase"), "opened after 3rd consecutive failure")
check(breaker.allowsRequest(provider: "AMLL"), "other provider unaffected by NetEase circuit open")
breakerNow = breakerNow.addingTimeInterval(61)
check(breaker.allowsRequest(provider: "NetEase"), "half-open probe allowed after 60s cooldown")
breaker.recordSuccess(provider: "NetEase")
check(breaker.allowsRequest(provider: "NetEase"), "remains closed after probe succeeds")

// MARK: - 4. Backward-compatible Codable for KaraokeLyricsDto & BilingualLyricsOptions

let legacyKaraokeJSON = """
{"lines":[{"syllables":[{"text":"Hello","startMs":1000,"endMs":1500,"isPartOfWord":false}],"startMs":1000,"endMs":1500}],"songWriters":[]}
"""
let decodedLegacy = try? JSONDecoder().decode(KaraokeLyricsDto.self, from: Data(legacyKaraokeJSON.utf8))
check(decodedLegacy?.lines.count == 1 && decodedLegacy?.hasTranslations == false,
      "pre-bilingual KaraokeLyricsDto JSON decodes cleanly")

let enriched = decodedLegacy?.applyingTranslations(["你好"], languageCode: "zh-Hans", origin: .provider, providerName: "NetEase")
let roundTrippedData = try? JSONEncoder().encode(enriched)
let roundTripped = roundTrippedData.flatMap { try? JSONDecoder().decode(KaraokeLyricsDto.self, from: $0) }
check(roundTripped?.lines.first?.translation == "你好"
      && roundTripped?.translationOrigin == .provider
      && roundTripped?.translationProviderName == "NetEase",
      "bilingual KaraokeLyricsDto round-trips Codable")

let emptyOpts = try? JSONDecoder().decode(BilingualLyricsOptions.self, from: Data("{}".utf8))
check(emptyOpts == BilingualLyricsOptions(), "BilingualLyricsOptions decodes tolerantly from empty JSON")

let legacyDisabledOpts = try? JSONDecoder().decode(BilingualLyricsOptions.self, from: Data(#"{"enabled":false}"#.utf8))
check(legacyDisabledOpts?.enabled == false && legacyDisabledOpts?.effectiveDisplayMode == .originalOnly,
      "legacy enabled=false JSON maps to originalOnly displayMode")

var modeOpts = BilingualLyricsOptions()
modeOpts.setDisplayMode(.translationOnly)
check(modeOpts.enabled == true && modeOpts.effectiveDisplayMode == .translationOnly,
      "setDisplayMode(.translationOnly) enables bilingual and selects translationOnly")
modeOpts.setDisplayMode(.originalOnly)
check(modeOpts.enabled == false && modeOpts.effectiveDisplayMode == .originalOnly,
      "setDisplayMode(.originalOnly) disables bilingual and selects originalOnly")
modeOpts.setDisplayMode(.bilingual)
modeOpts.preferredTranslationSource = .appleTranslate
modeOpts.playbackSheetStyle = .compact
let encodedModeOpts = try? JSONEncoder().encode(modeOpts)
let decodedModeOpts = encodedModeOpts.flatMap { try? JSONDecoder().decode(BilingualLyricsOptions.self, from: $0) }
check(decodedModeOpts?.displayMode == .bilingual
      && decodedModeOpts?.preferredTranslationSource == .appleTranslate
      && decodedModeOpts?.playbackSheetStyle == .compact,
      "BilingualLyricsOptions round-trips displayMode, preferredTranslationSource, and playbackSheetStyle")

// Non-1:1 partial translation filtering for translationOnly mode
let mixedLyrics = KaraokeLyricsDto(
    lines: [
        KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "Hello", startMs: 1000, endMs: 1500, isPartOfWord: false)], startMs: 1000, endMs: 1500, translation: "你好"),
        KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "Yeah", startMs: 2000, endMs: 2400, isPartOfWord: false)], startMs: 2000, endMs: 2400, translation: nil),
        KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "Oh", startMs: 3000, endMs: 3400, isPartOfWord: false)], startMs: 3000, endMs: 3400, translation: "♪"),
        KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "(echo)", startMs: 3500, endMs: 3800, isPartOfWord: false)], startMs: 3500, endMs: 3800, isBackground: true, translation: "回声"),
        KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "World", startMs: 4000, endMs: 4500, isPartOfWord: false)], startMs: 4000, endMs: 4500, translation: "世界")
    ],
    songWriters: [],
    providerCode: nil
)
check(mixedLyrics.hasTranslations && mixedLyrics.translatedLineIndices == [0, 4],
      "translatedLineIndices omits untranslated, music-note, and background lines")
let strippedLyrics = mixedLyrics.strippingTranslations()
check(!strippedLyrics.hasTranslations && strippedLyrics.translatedLineIndices.isEmpty && strippedLyrics.lines.count == mixedLyrics.lines.count,
      "strippingTranslations removes all translations while preserving original lines")

// MARK: - 5. Configurable disk cache limit, byte accounting, and prefetchCount Codable

let limitDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("eevee-bilingual-limit-\(UUID().uuidString)", isDirectory: true)
defer { try? FileManager.default.removeItem(at: limitDir) }

var dynamicLimit = 2
let limitedCache = BilingualTranslationCache(
    directory: limitDir,
    now: { fakeNow },
    maxDiskEntriesProvider: { dynamicLimit }
)
for i in 1...4 {
    limitedCache.save(
        contentHash: "track-hash-\(i)",
        targetLanguage: "zh-Hans",
        origin: .provider,
        providerName: "NetEase",
        lines: ["译文 \(i)"]
    )
    usleep(5_000)
}
check(limitedCache.cachedDiskCount() == 2, "disk cache pruned to configured dynamic limit (2)")
check(limitedCache.cachedDiskBytes() > 0, "cachedDiskBytes reports non-zero size for cached files")

dynamicLimit = 0
limitedCache.pruneToCurrentLimit()
check(limitedCache.cachedDiskCount() == 0 && limitedCache.cachedDiskBytes() == 0,
      "setting cache limit to 0 clears disk cache files")
limitedCache.save(
    contentHash: "track-hash-off",
    targetLanguage: "zh-Hans",
    origin: .provider,
    providerName: "NetEase",
    lines: ["仅内存"]
)
check(limitedCache.cachedDiskCount() == 0, "cache limit 0 keeps entries in memory without writing to disk")
check(limitedCache.lookup(contentHash: "track-hash-off", targetLanguage: "zh-Hans")?.lines == ["仅内存"],
      "cache limit 0 still serves in-memory hits")

var cachePrefOpts = BilingualLyricsOptions()
cachePrefOpts.cacheLimit = .entries200
cachePrefOpts.prefetchCount = .songs3
let encodedCachePref = try? JSONEncoder().encode(cachePrefOpts)
let decodedCachePref = encodedCachePref.flatMap { try? JSONDecoder().decode(BilingualLyricsOptions.self, from: $0) }
check(decodedCachePref?.cacheLimit == .entries200 && decodedCachePref?.prefetchCount == .songs3,
      "BilingualLyricsOptions round-trips cacheLimit and prefetchCount")

print(failures == 0 ? "BilingualCacheAndLanguage: all checks passed" : "BilingualCacheAndLanguage: \(failures) failed")
exit(failures == 0 ? 0 : 1)
