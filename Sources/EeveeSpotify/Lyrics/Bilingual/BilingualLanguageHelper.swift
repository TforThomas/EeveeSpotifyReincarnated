import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Pure-Foundation language detection, normalization, and hashing helpers for bilingual lyrics.
enum BilingualLanguageHelper {
    /// Normalizes a line for cross-source text matching and hashing (NFKC, case-folded, punctuation stripped).
    /// Never used for display text.
    static func normalizedForMatch(_ text: String) -> String {
        let folded = text
            .precomposedStringWithCompatibilityMapping
            .lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2018}", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\u{00B4}", with: "")
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(folded.unicodeScalars.count)
        var lastWasSpace = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                scalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                scalars.append(" ")
                lastWasSpace = true
            }
        }
        if scalars.last == " " { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Tokenizes normalized text so both space-delimited scripts (Latin/Cyrillic/Korean) and unspaced CJK
    /// scripts (Chinese/Japanese) produce meaningful tokens for similarity scoring.
    static func similarityTokens(_ text: String) -> [String] {
        let norm = normalizedForMatch(text)
        guard !norm.isEmpty else { return [] }
        var tokens: [String] = []
        var asciiBuf = ""
        func flushAscii() {
            if !asciiBuf.isEmpty {
                tokens.append(asciiBuf)
                asciiBuf = ""
            }
        }
        for scalar in norm.unicodeScalars {
            if scalar == " " {
                flushAscii()
            } else if isCJKScalar(scalar) {
                flushAscii()
                tokens.append(String(scalar))
            } else {
                asciiBuf.unicodeScalars.append(scalar)
            }
        }
        flushAscii()
        return tokens
    }

    /// Token Dice + bigram similarity in [0, 1], works cleanly for both English/European and CJK lyrics.
    static func lineSimilarity(_ a: String, _ b: String) -> Double {
        let na = normalizedForMatch(a)
        let nb = normalizedForMatch(b)
        if na.isEmpty && nb.isEmpty { return 1.0 }
        if na.isEmpty || nb.isEmpty { return 0.0 }
        if na == nb { return 1.0 }

        let ta = similarityTokens(na)
        let tb = similarityTokens(nb)
        guard !ta.isEmpty, !tb.isEmpty else { return 0.0 }

        var countsA: [String: Int] = [:]
        for t in ta { countsA[t, default: 0] += 1 }
        var countsB: [String: Int] = [:]
        for t in tb { countsB[t, default: 0] += 1 }

        var overlap = 0
        for (token, count) in countsA {
            overlap += min(count, countsB[token] ?? 0)
        }
        let dice = Double(2 * overlap) / Double(ta.count + tb.count)

        // Character-level Levenshtein boost for short lines where a single typo changes a word token.
        let ca = Array(na)
        let cb = Array(nb)
        let maxLen = max(ca.count, cb.count)
        if maxLen <= 64 {
            let dist = levenshteinDistance(ca, cb)
            let charSim = max(0.0, 1.0 - Double(dist) / Double(maxLen))
            return max(dice, charSim)
        }
        return dice
    }

    /// Deterministic 64-bit FNV-1a hex hash over normalized lyric lines for cache invalidation.
    static func lyricsContentHash(_ lines: [String]) -> String {
        let joined = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "♪" }
            .joined(separator: "\n")
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in joined.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }

    /// Detects the dominant canonical language code (`zh-Hans`, `zh-Hant`, `ja`, `ko`, `en`, ...) of a song's
    /// lyrics by aggregating across lines (avoids unreliable detection on single short lines).
    static func detectLanguage(of lines: [String]) -> String? {
        let sample = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "♪" }
            .prefix(40)
            .joined(separator: "\n")
        guard !sample.isEmpty else { return nil }

        // Script-based fast path for CJK languages where statistical taggers frequently confuse Japanese/Chinese
        // or return bare "zh" without script distinction.
        var kanaCount = 0
        var hangulCount = 0
        var hanCount = 0
        var latinCount = 0
        var cyrillicCount = 0

        for scalar in sample.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) {
                kanaCount += 1
            } else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                hangulCount += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                hanCount += 1
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) {
                latinCount += 1
            } else if (0x0400...0x04FF).contains(v) {
                cyrillicCount += 1
            }
        }

        let totalScript = kanaCount + hangulCount + hanCount + latinCount + cyrillicCount
        if totalScript > 0 {
            if kanaCount >= 3 && Double(kanaCount + hanCount) / Double(totalScript) >= 0.25 {
                return "ja"
            }
            if hangulCount >= 4 && Double(hangulCount) / Double(totalScript) >= 0.25 {
                return "ko"
            }
            if hanCount >= 4 && kanaCount == 0 && hangulCount == 0
                && Double(hanCount) / Double(totalScript) >= 0.35 {
                return detectChineseScript(sample)
            }
        }

        #if canImport(NaturalLanguage)
        if #available(iOS 12.0, macOS 10.14, *) {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(sample)
            if let dominant = recognizer.dominantLanguage, dominant != .undetermined {
                let code = canonicalCode(dominant.rawValue)
                if code.hasPrefix("zh") {
                    return detectChineseScript(sample)
                }
                return code
            }
        }
        #endif

        if let taggerLang = NSLinguisticTagger.dominantLanguage(for: sample) {
            let code = canonicalCode(taggerLang)
            if code.hasPrefix("zh") {
                return detectChineseScript(sample)
            }
            return code
        }

        if cyrillicCount > latinCount && cyrillicCount >= 4 { return "ru" }
        if latinCount >= 4 { return "en" }
        return nil
    }

    /// Distinguishes Simplified vs Traditional Chinese using high-frequency distinct characters.
    static func detectChineseScript(_ text: String) -> String {
        var simp = 0
        var trad = 0
        for ch in text {
            if simplifiedMarkers.contains(ch) { simp += 1 }
            if traditionalMarkers.contains(ch) { trad += 1 }
        }
        if trad > simp { return "zh-Hant" }
        return "zh-Hans"
    }

    /// Normalizes a BCP-47 tag into canonical form (`zh-Hans`, `zh-Hant`, `en`, `ja`, `ko`, ...).
    static func canonicalCode(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !cleaned.isEmpty else { return "" }
        if cleaned.hasPrefix("zh") {
            if cleaned.contains("hant")
                || cleaned.contains("-tw")
                || cleaned.contains("-hk")
                || cleaned.contains("-mo") {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        return cleaned.split(separator: "-").first.map(String.init) ?? cleaned
    }

    /// Whether two language codes refer to the same language (e.g. `en-US` and `en`, or `zh-CN` and `zh-Hans`).
    static func isSameLanguage(_ lhs: String, _ rhs: String) -> Bool {
        let a = canonicalCode(lhs)
        let b = canonicalCode(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        // Bare Chinese ("zh") matches either script for skip checks, while zh-Hans vs zh-Hant stay distinct.
        if (a == "zh" && b.hasPrefix("zh")) || (b == "zh" && a.hasPrefix("zh")) {
            return true
        }
        return false
    }

    /// Whether a provider's translation language satisfies the user's target language.
    /// Allows `zh-Hans` <-> `zh-Hant` fallback when exact script isn't available only if `allowChineseScriptFallback` is true.
    static func matchesTarget(
        candidateLanguage: String,
        targetCode: String,
        allowChineseScriptFallback: Bool = true
    ) -> Bool {
        let cand = canonicalCode(candidateLanguage)
        let target = canonicalCode(targetCode)
        guard !cand.isEmpty, !target.isEmpty else { return false }
        if cand == target { return true }
        if allowChineseScriptFallback, cand.hasPrefix("zh"), target.hasPrefix("zh") {
            return true
        }
        return false
    }

    /// Returns false when the lyrics are already predominantly in `targetCode` or contain no translatable text.
    static func needsTranslation(lines: [String], targetCode: String) -> Bool {
        let meaningful = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "♪" }
        guard !meaningful.isEmpty else { return false }
        guard let detected = detectLanguage(of: meaningful) else { return true }
        // Skip when already the same language (including zh-Hans vs zh-Hant: don't machine-translate Chinese to Chinese).
        if isSameLanguage(detected, targetCode) { return false }
        if detected.hasPrefix("zh") && canonicalCode(targetCode).hasPrefix("zh") { return false }
        return true
    }

    /// Picks the best translation language key from a dictionary of `[langCode: text]` (e.g., multi-language TTML).
    static func pickBestLanguageKey(from availableKeys: [String], targetCode: String) -> String? {
        guard !availableKeys.isEmpty else { return nil }
        let target = canonicalCode(targetCode)
        if let exact = availableKeys.first(where: { canonicalCode($0) == target }) {
            return exact
        }
        if target.hasPrefix("zh"),
           let anyChinese = availableKeys.first(where: { canonicalCode($0).hasPrefix("zh") }) {
            return anyChinese
        }
        return nil
    }

    /// Whether a line is just a metadata/credit header (e.g. `翻译 : ...`, `作词 : ...`) that shouldn't be
    /// paired as a lyric translation.
    static func isCreditLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let prefixes = [
            "作词", "作曲", "编曲", "制作人", "混音", "母带", "录音",
            "翻译", "译词", "词", "曲", "演唱",
            "作詞", "編曲", "製作人", "翻譯", "譯詞",
            "Lyrics by", "Composed by", "Arranged by", "Translated by", "Translation by"
        ]
        return prefixes.contains { prefix in
            guard trimmed.hasPrefix(prefix) else { return false }
            let tail = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return tail.hasPrefix(":") || tail.hasPrefix("：")
        }
    }

    // MARK: - Private helpers

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }

    private static func levenshteinDistance(_ a: [Character], _ b: [Character]) -> Int {
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    private static let simplifiedMarkers: Set<Character> = Set(
        "这为国个发时来没说对会里过爱让从还经动实进样与见现总给关点声听梦离风远边飞欢伤泪写话车门问间开电长书画乐觉"
    )
    private static let traditionalMarkers: Set<Character> = Set(
        "這為國個發時來沒說對會裡過愛讓從還經動實進樣與見現總給關點聲聽夢離風遠邊飛歡傷淚寫話車門問間開電長書畫樂覺"
    )
}
