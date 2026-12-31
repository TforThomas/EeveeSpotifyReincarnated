import Foundation

/// High-coverage bilingual alignment algorithms:
/// 1. Same-source timestamp alignment (500 ms default tolerance, partial coverage & missing lines supported)
/// 2. Cross-source monotonic dynamic programming alignment (offset estimation, 1:1 / 1:2 / 2:1 / skip,
///    repeated-chorus order preservation, and coverage/residual quality gates).
enum BilingualAlignment {
    /// A lyric line on the primary timeline.
    struct TimedLine {
        var text: String
        var startMs: Int?
    }

    /// A lyric line from a donor provider carrying both its original text and its translation.
    struct DonorLine {
        var text: String
        var startMs: Int?
        var translation: String?
    }

    struct CrossSourceResult {
        /// Aligned translation for each primary line (same count as `primary`; nil when a line had no match).
        var translations: [String?]
        /// Fraction of meaningful primary lines that received a translation.
        var coverage: Double
        /// Estimated constant timing drift (donorStartMs - primaryStartMs) in ms, if timed.
        var estimatedOffsetMs: Int?
        /// Median absolute residual in ms after removing `estimatedOffsetMs`, if timed.
        var medianResidualMs: Double?
    }

    // MARK: - 1. Same-source timestamp alignment (e.g. NetEase yrc/lrc + ytlrc/tlyric)

    /// Aligns timestamped translations from the SAME provider onto the body lines.
    /// Tolerates up to `toleranceMs` drift (default 500 ms per reference §8), skipped instrumental/empty lines,
    /// and credit headers, while preserving monotonic order and rejecting clearly mismatched sheets.
    static func alignSameSource(
        translationTimed: [(startMs: Int, text: String)],
        bodyOffsetsMs: [Int?],
        bodyTexts: [String]? = nil,
        toleranceMs: Int = 500,
        minCoverage: Double = 0.25
    ) -> [String?]? {
        guard !translationTimed.isEmpty, !bodyOffsetsMs.isEmpty else { return nil }

        // Filter out empty lines and credit headers ("翻译 : ...", "作词 : ..."), then sort stably by timestamp.
        let cleaned = translationTimed
            .enumerated()
            .compactMap { idx, item -> (order: Int, startMs: Int, text: String)? in
                let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !BilingualLanguageHelper.isCreditLine(trimmed) else { return nil }
                return (idx, item.startMs, trimmed)
            }
            .sorted { ($0.startMs, $0.order) < ($1.startMs, $1.order) }

        guard !cleaned.isEmpty else { return nil }

        // Collapse multiple translation entries that share the exact same timestamp by joining them cleanly
        // (some providers emit two translation lines at one timestamp).
        var collapsed: [(startMs: Int, text: String)] = []
        for entry in cleaned {
            if let last = collapsed.last, last.startMs == entry.startMs {
                if last.text != entry.text {
                    collapsed[collapsed.count - 1].text = last.text + " / " + entry.text
                }
            } else {
                collapsed.append((entry.startMs, entry.text))
            }
        }

        // Collect valid timed body lines in timestamp order.
        let bodyEntries: [(index: Int, offsetMs: Int, meaningful: Bool)] = bodyOffsetsMs.enumerated().compactMap { idx, offset in
            guard let offset else { return nil }
            let text = bodyTexts.flatMap { idx < $0.count ? $0[idx] : nil }
            let meaningful: Bool
            if let text {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                meaningful = !t.isEmpty && t != "♪"
            } else {
                meaningful = true
            }
            return (idx, offset, meaningful)
        }
        guard !bodyEntries.isEmpty else { return nil }

        let sortedBody = bodyEntries.sorted { ($0.offsetMs, $0.index) < ($1.offsetMs, $1.index) }

        // Two-pointer greedy monotonic matching minimizing |bodyOffset - transStart| within toleranceMs.
        var result = [String?](repeating: nil, count: bodyOffsetsMs.count)
        var transCursor = 0
        var matchedMeaningful = 0
        var totalMeaningful = 0

        for body in sortedBody {
            if body.meaningful { totalMeaningful += 1 }

            // Advance past translations that are strictly too early for this body line.
            while transCursor < collapsed.count,
                  collapsed[transCursor].startMs < body.offsetMs - toleranceMs {
                transCursor += 1
            }

            // Pick the closest available translation within toleranceMs without jumping past a much better
            // match for the next body line.
            var bestIdx: Int?
            var bestDelta = Int.max
            var scan = transCursor
            while scan < collapsed.count,
                  collapsed[scan].startMs <= body.offsetMs + toleranceMs {
                let delta = abs(collapsed[scan].startMs - body.offsetMs)
                if delta < bestDelta {
                    bestDelta = delta
                    bestIdx = scan
                }
                scan += 1
            }

            if let picked = bestIdx {
                // If this translation is much closer to the next body line (and body is already within range
                // only loosely), leave it for the next body line.
                let nextBodyIdx = sortedBody.firstIndex(where: { $0.index == body.index }).map { $0 + 1 }
                if let nextIdx = nextBodyIdx, nextIdx < sortedBody.count {
                    let nextDelta = abs(collapsed[picked].startMs - sortedBody[nextIdx].offsetMs)
                    if nextDelta + 50 < bestDelta && bestDelta > 150 {
                        continue
                    }
                }
                result[body.index] = collapsed[picked].text
                transCursor = picked + 1
                if body.meaningful { matchedMeaningful += 1 }
            }
        }

        let denom = max(1, totalMeaningful)
        let coverage = Double(matchedMeaningful) / Double(denom)
        guard matchedMeaningful > 0, coverage >= minCoverage else {
            return nil
        }

        return result
    }

    // MARK: - 2. Cross-source monotonic DP alignment (§8)

    /// Aligns translations from a donor provider onto a primary track's lyrics by verifying that both carry
    /// the same recording's original lyrics, estimating timing offset from anchors, and running monotonic DP
    /// (supporting skip, 1:1, 1:2, 2:1 while preserving repeated-chorus order).
    ///
    /// Returns `nil` when alignment coverage is too low or timing residuals indicate a different recording.
    static func alignCrossSource(
        primary: [TimedLine],
        donor: [DonorLine],
        minCoverage: Double = 0.70,
        maxMedianResidualMs: Double = 2_000
    ) -> CrossSourceResult? {
        // Keep indices of meaningful (non-empty, non-note) lines on both sides.
        let pIndices = primary.indices.filter { idx in
            let t = primary[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && t != "♪"
        }
        let dIndices = donor.indices.filter { idx in
            let t = donor[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty && t != "♪" && !BilingualLanguageHelper.isCreditLine(t)
        }

        guard !pIndices.isEmpty, !dIndices.isEmpty else { return nil }
        let donorHasTranslations = dIndices.contains {
            !(donor[$0].translation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        guard donorHasTranslations else { return nil }

        let m = pIndices.count
        let n = dIndices.count
        // Bound DP work on unusually long tracks (e.g. medleys) to keep alignment sub-50ms on mobile.
        guard m <= 400, n <= 400 else { return nil }

        let pTexts = pIndices.map { primary[$0].text }
        let dTexts = dIndices.map { donor[$0].text }
        let pTimes = pIndices.map { primary[$0].startMs }
        let dTimes = dIndices.map { donor[$0].startMs }

        // Precompute pairwise line text similarity matrix.
        var sim = [[Double]](repeating: [Double](repeating: 0, count: n), count: m)
        for i in 0..<m {
            for j in 0..<n {
                sim[i][j] = BilingualLanguageHelper.lineSimilarity(pTexts[i], dTexts[j])
            }
        }

        // Step 1: Estimate constant timing drift (donor - primary) from high-confidence unique/monotonic anchors.
        var anchorDrifts: [Double] = []
        var lastAnchorJ = -1
        for i in 0..<m {
            guard let pt = pTimes[i] else { continue }
            var bestJ = -1
            var bestSim = 0.80
            for j in (lastAnchorJ + 1)..<n {
                if sim[i][j] > bestSim {
                    bestSim = sim[i][j]
                    bestJ = j
                }
            }
            if bestJ >= 0, let dt = dTimes[bestJ] {
                anchorDrifts.append(Double(dt - pt))
                lastAnchorJ = bestJ
            }
        }
        let estimatedOffset: Double?
        if !anchorDrifts.isEmpty {
            let sorted = anchorDrifts.sorted()
            let mid = sorted.count / 2
            estimatedOffset = sorted.count % 2 == 1
                ? sorted[mid]
                : (sorted[mid - 1] + sorted[mid]) / 2.0
        } else {
            estimatedOffset = nil
        }

        // Step 2: Monotonic Dynamic Programming maximizing total alignment score.
        // Transitions:
        //  0 = skip primary[i-1]
        //  1 = skip donor[j-1]
        //  2 = 1:1 (primary[i-1] <-> donor[j-1])
        //  3 = 1:2 (primary[i-1] <-> donor[j-2] + donor[j-1])
        //  4 = 2:1 (primary[i-2] + primary[i-1] <-> donor[j-1])
        let skipPrimaryPenalty = -0.25
        let skipDonorPenalty = -0.15
        let negInf = -1e9

        func timingBonus(pMs: Int?, dMs: Int?) -> Double {
            guard let pMs, let dMs, let offset = estimatedOffset else { return 0.0 }
            let residual = abs(Double(dMs - pMs) - offset)
            if residual <= 500 { return 0.25 }
            if residual <= 1_500 { return 0.10 }
            if residual <= 3_000 { return -0.10 }
            return -0.60
        }

        var dp = [[Double]](repeating: [Double](repeating: negInf, count: n + 1), count: m + 1)
        var back = [[UInt8]](repeating: [UInt8](repeating: 0, count: n + 1), count: m + 1)
        dp[0][0] = 0
        for i in 1...m {
            dp[i][0] = dp[i - 1][0] + skipPrimaryPenalty
            back[i][0] = 0
        }
        for j in 1...n {
            dp[0][j] = dp[0][j - 1] + skipDonorPenalty
            back[0][j] = 1
        }

        for i in 1...m {
            for j in 1...n {
                // Skip primary
                var best = dp[i - 1][j] + skipPrimaryPenalty
                var choice: UInt8 = 0

                // Skip donor
                let skipD = dp[i][j - 1] + skipDonorPenalty
                if skipD > best {
                    best = skipD
                    choice = 1
                }

                // 1:1 match
                let s11 = sim[i - 1][j - 1]
                if s11 >= 0.45 {
                    let score = dp[i - 1][j - 1] + (s11 * 2.0 - 0.5) + timingBonus(pMs: pTimes[i - 1], dMs: dTimes[j - 1])
                    if score > best {
                        best = score
                        choice = 2
                    }
                }

                // 1:2 match (one primary line split into two donor lines)
                if j >= 2 {
                    let mergedDonor = dTexts[j - 2] + " " + dTexts[j - 1]
                    let s12 = BilingualLanguageHelper.lineSimilarity(pTexts[i - 1], mergedDonor)
                    if s12 >= 0.65 && s12 > max(sim[i - 1][j - 2], sim[i - 1][j - 1]) + 0.08 {
                        let score = dp[i - 1][j - 2] + (s12 * 2.0 - 0.65) + timingBonus(pMs: pTimes[i - 1], dMs: dTimes[j - 2])
                        if score > best {
                            best = score
                            choice = 3
                        }
                    }
                }

                // 2:1 match (two primary lines merged into one donor line)
                if i >= 2 {
                    let mergedPrimary = pTexts[i - 2] + " " + pTexts[i - 1]
                    let s21 = BilingualLanguageHelper.lineSimilarity(mergedPrimary, dTexts[j - 1])
                    if s21 >= 0.65 && s21 > max(sim[i - 2][j - 1], sim[i - 1][j - 1]) + 0.08 {
                        let score = dp[i - 2][j - 1] + (s21 * 2.0 - 0.65) + timingBonus(pMs: pTimes[i - 2], dMs: dTimes[j - 1])
                        if score > best {
                            best = score
                            choice = 4
                        }
                    }
                }

                dp[i][j] = best
                back[i][j] = choice
            }
        }

        // Step 3: Backtrack to extract aligned translations & quality metrics.
        var aligned = [String?](repeating: nil, count: primary.count)
        var alignedPrimaryCount = 0
        var translatedPrimaryCount = 0
        var matchedDrifts: [Double] = []

        var i = m
        var j = n
        while i > 0 || j > 0 {
            let move = back[i][j]
            switch move {
            case 2: // 1:1
                let pOrig = pIndices[i - 1]
                let dOrig = dIndices[j - 1]
                alignedPrimaryCount += 1
                if let tr = donor[dOrig].translation?.trimmingCharacters(in: .whitespacesAndNewlines), !tr.isEmpty {
                    aligned[pOrig] = tr
                    translatedPrimaryCount += 1
                }
                if let pt = pTimes[i - 1], let dt = dTimes[j - 1] {
                    matchedDrifts.append(Double(dt - pt))
                }
                i -= 1; j -= 1
            case 3: // 1:2
                let pOrig = pIndices[i - 1]
                let d1 = donor[dIndices[j - 2]].translation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let d2 = donor[dIndices[j - 1]].translation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let joined = [d1, d2].filter { !$0.isEmpty }.joined(separator: " ")
                alignedPrimaryCount += 1
                if !joined.isEmpty {
                    aligned[pOrig] = joined
                    translatedPrimaryCount += 1
                }
                if let pt = pTimes[i - 1], let dt = dTimes[j - 2] {
                    matchedDrifts.append(Double(dt - pt))
                }
                i -= 1; j -= 2
            case 4: // 2:1
                let pOrigFirst = pIndices[i - 2]
                let dOrig = dIndices[j - 1]
                alignedPrimaryCount += 2
                if let tr = donor[dOrig].translation?.trimmingCharacters(in: .whitespacesAndNewlines), !tr.isEmpty {
                    aligned[pOrigFirst] = tr
                    translatedPrimaryCount += 1
                }
                if let pt = pTimes[i - 2], let dt = dTimes[j - 1] {
                    matchedDrifts.append(Double(dt - pt))
                }
                i -= 2; j -= 1
            case 1:
                j -= 1
            default:
                i -= 1
            }
        }

        // Step 4: Quality gates (§8 — reject low coverage or large timing drift instead of force-stitching).
        let textMatchCoverage = Double(alignedPrimaryCount) / Double(m)
        let translationCoverage = Double(translatedPrimaryCount) / Double(m)
        let effectiveMinCoverage = m >= 8 ? max(minCoverage, 0.70) : min(minCoverage, 0.50)

        guard textMatchCoverage >= effectiveMinCoverage,
              translationCoverage >= min(0.50, effectiveMinCoverage) else {
            return nil
        }

        var finalOffsetMs: Int?
        var medianResidual: Double?
        if matchedDrifts.count >= 2 {
            let sortedDrifts = matchedDrifts.sorted()
            let mid = sortedDrifts.count / 2
            let med = sortedDrifts.count % 2 == 1
                ? sortedDrifts[mid]
                : (sortedDrifts[mid - 1] + sortedDrifts[mid]) / 2.0
            finalOffsetMs = Int(med.rounded())

            let residuals = matchedDrifts.map { abs($0 - med) }.sorted()
            let rMid = residuals.count / 2
            let medRes = residuals.count % 2 == 1
                ? residuals[rMid]
                : (residuals[rMid - 1] + residuals[rMid]) / 2.0
            medianResidual = medRes

            if medRes > maxMedianResidualMs {
                return nil
            }
        }

        return CrossSourceResult(
            translations: aligned,
            coverage: translationCoverage,
            estimatedOffsetMs: finalOffsetMs,
            medianResidualMs: medianResidual
        )
    }
}
