import Foundation

var failures = 0
func check(_ condition: Bool, _ message: String) {
    if condition {
        print("ok  ", message)
    } else {
        print("FAIL", message)
        failures += 1
    }
}

// MARK: - 1. Same-source timestamp alignment (500ms tolerance, missing lines, credit headers)

let neteaseBodyOffsets: [Int?] = [10_000, 14_000, 18_000, 22_000, 26_000]
let neteaseBodyTexts = [
    "Hello darkness my old friend",
    "I've come to talk with you again",
    "♪",
    "Because a vision softly creeping",
    "Left its seeds while I was sleeping"
]

// Includes a credit line ("翻译 : 某译者"), omits the instrumental "♪" line, and has 150-450ms drift vs YRC.
let neteaseTlyric: [(startMs: Int, text: String)] = [
    (0, "翻译 : 某译者"),
    (10_180, "你好黑暗 我的老朋友"),
    (14_420, "我又来和你交谈"),
    (21_600, "因为一个幻象悄然浮现"),
    (26_050, "在我熟睡时播下种子")
]

let sameAligned = BilingualAlignment.alignSameSource(
    translationTimed: neteaseTlyric,
    bodyOffsetsMs: neteaseBodyOffsets,
    bodyTexts: neteaseBodyTexts
)
check(sameAligned != nil, "same-source 500ms tolerant alignment succeeded")
check(sameAligned?[0] == "你好黑暗 我的老朋友", "line 0 aligned across +180ms drift")
check(sameAligned?[1] == "我又来和你交谈", "line 1 aligned across +420ms drift")
check(sameAligned?[2] == nil, "instrumental line kept untranslated")
check(sameAligned?[3] == "因为一个幻象悄然浮现", "line 3 aligned across -400ms drift")
check(sameAligned?[4] == "在我熟睡时播下种子", "line 4 aligned")

// Beyond 500ms tolerance -> rejected
let farDrift: [(startMs: Int, text: String)] = [
    (11_200, "错位一"),
    (15_500, "错位二"),
    (23_300, "错位三"),
    (27_800, "错位四")
]
check(
    BilingualAlignment.alignSameSource(
        translationTimed: farDrift,
        bodyOffsetsMs: neteaseBodyOffsets,
        bodyTexts: neteaseBodyTexts
    ) == nil,
    "translation sheet drifted >500ms rejected"
)

// Duplicate translation timestamp collapses cleanly instead of rejecting the song
let dupStamps: [(startMs: Int, text: String)] = [
    (10_000, "第一句"),
    (10_000, "补充"),
    (14_000, "第二句"),
    (22_000, "第三句"),
    (26_000, "第四句")
]
let dupAligned = BilingualAlignment.alignSameSource(
    translationTimed: dupStamps,
    bodyOffsetsMs: neteaseBodyOffsets,
    bodyTexts: neteaseBodyTexts
)
check(dupAligned?[0] == "第一句 / 补充", "duplicate timestamp translation collapsed cleanly")

// MARK: - 2. Cross-source monotonic DP alignment (drift offset, 1:2, 2:1, repeated chorus, rejection gates)

let chorus = "And I will always love you"
let primarySong: [BilingualAlignment.TimedLine] = [
    .init(text: "If I should stay", startMs: 10_000),
    .init(text: "I would only be in your way", startMs: 14_000),
    .init(text: chorus, startMs: 18_000),
    .init(text: "Bittersweet memories", startMs: 30_000),
    .init(text: "That is all I'm taking with me", startMs: 34_000),
    .init(text: chorus, startMs: 38_000),
    .init(text: "So goodbye please don't cry", startMs: 50_000),
    .init(text: chorus, startMs: 54_000)
]

// Donor has a +2500ms constant offset, an extra intro credit line, minor punctuation differences,
// and slightly different translations for chorus occurrences to verify order preservation.
let donorSong: [BilingualAlignment.DonorLine] = [
    .init(text: "作词 : Dolly Parton", startMs: 0, translation: nil),
    .init(text: "If I should stay,", startMs: 12_500, translation: "如果我留下来"),
    .init(text: "I would only be in your way.", startMs: 16_520, translation: "我只会成为你的羁绊"),
    .init(text: "And I will always love you!", startMs: 20_490, translation: "我将永远爱你（一）"),
    .init(text: "Bittersweet memories", startMs: 32_510, translation: "苦乐参半的回忆"),
    .init(text: "That is all I am taking with me", startMs: 36_480, translation: "那是我带走的全部"),
    .init(text: "And I will always love you", startMs: 40_500, translation: "我将永远爱你（二）"),
    .init(text: "So goodbye, please don't cry", startMs: 52_500, translation: "再见 请不要哭泣"),
    .init(text: "And I will always love you", startMs: 56_510, translation: "我将永远爱你（三）")
]

let crossResult = BilingualAlignment.alignCrossSource(primary: primarySong, donor: donorSong)
check(crossResult != nil, "cross-source alignment with +2500ms offset succeeded")
if let crossResult {
    check(crossResult.coverage == 1.0, "full 100% coverage achieved: \(crossResult.coverage)")
    check(abs((crossResult.estimatedOffsetMs ?? 0) - 2500) <= 50, "estimated offset near +2500ms: \(String(describing: crossResult.estimatedOffsetMs))")
    check(crossResult.translations[0] == "如果我留下来", "line 0 translation aligned")
    check(crossResult.translations[2] == "我将永远爱你（一）", "1st chorus preserved in order")
    check(crossResult.translations[5] == "我将永远爱你（二）", "2nd chorus preserved in order")
    check(crossResult.translations[7] == "我将永远爱你（三）", "3rd chorus preserved in order")
}

// 1:2 split line test (one primary line maps to two consecutive donor lines)
let primarySplit: [BilingualAlignment.TimedLine] = [
    .init(text: "Hello world how are you doing tonight", startMs: 1_000),
    .init(text: "We are standing under the bright moonlight", startMs: 5_000),
    .init(text: "Never gonna let this moment fade away", startMs: 9_000),
    .init(text: "Sing along with me until the dawn", startMs: 13_000)
]
let donorSplit: [BilingualAlignment.DonorLine] = [
    .init(text: "Hello world", startMs: 1_000, translation: "你好世界"),
    .init(text: "how are you doing tonight", startMs: 2_500, translation: "今晚过得怎么样"),
    .init(text: "We are standing under the bright moonlight", startMs: 5_000, translation: "我们站在皎洁的月光下"),
    .init(text: "Never gonna let this moment fade away", startMs: 9_000, translation: "绝不让这一刻消逝"),
    .init(text: "Sing along with me until the dawn", startMs: 13_000, translation: "陪我唱到黎明")
]
let splitResult = BilingualAlignment.alignCrossSource(primary: primarySplit, donor: donorSplit)
check(splitResult?.translations[0] == "你好世界 今晚过得怎么样", "1:2 split line joined translation: \(String(describing: splitResult?.translations[0]))")

// CJK Japanese-to-Chinese cross-source alignment
let jpPrimary: [BilingualAlignment.TimedLine] = [
    .init(text: "夢ならばどれほどよかったでしょう", startMs: 10_000),
    .init(text: "未だにあなたのことを夢にみる", startMs: 15_000),
    .init(text: "忘れた物を取りに帰るように", startMs: 20_000),
    .init(text: "古びた思い出の埃を払う", startMs: 25_000)
]
let jpDonor: [BilingualAlignment.DonorLine] = [
    .init(text: "夢ならばどれほどよかったでしょう", startMs: 10_200, translation: "如果这一切都是梦境该有多好"),
    .init(text: "未だにあなたのことを夢にみる", startMs: 15_180, translation: "至今仍会在梦中与你相见"),
    .init(text: "忘れた物を取りに帰るように", startMs: 20_210, translation: "就像回家取回遗忘的物品一样"),
    .init(text: "古びた思い出の埃を払う", startMs: 25_190, translation: "拂去陈旧回忆上的尘埃")
]
let jpResult = BilingualAlignment.alignCrossSource(primary: jpPrimary, donor: jpDonor)
check(jpResult?.translations[0] == "如果这一切都是梦境该有多好", "Japanese CJK cross-source alignment succeeded")

// Wrong song must be rejected (never force-stitched)
let wrongDonor: [BilingualAlignment.DonorLine] = [
    .init(text: "Completely different song lyrics here", startMs: 10_000, translation: "完全不同的歌一"),
    .init(text: "Nothing matches the original track", startMs: 14_000, translation: "完全不同的歌二"),
    .init(text: "Another random verse goes on", startMs: 18_000, translation: "完全不同的歌三"),
    .init(text: "Final unrelated line of text", startMs: 30_000, translation: "完全不同的歌四")
]
check(
    BilingualAlignment.alignCrossSource(primary: primarySong, donor: wrongDonor) == nil,
    "completely different song rejected instead of force-stitching"
)

// Stretched live performance (timing residuals > 2000ms) rejected
let liveStretchedDonor = primarySong.enumerated().map { idx, line in
    BilingualAlignment.DonorLine(
        text: line.text,
        startMs: (line.startMs ?? 0) + idx * 4_000,
        translation: "译文\(idx)"
    )
}
check(
    BilingualAlignment.alignCrossSource(primary: primarySong, donor: liveStretchedDonor) == nil,
    "live/stretched recording with large timing residuals rejected"
)

print(failures == 0 ? "BilingualAlignment: all checks passed" : "BilingualAlignment: \(failures) failed")
exit(failures == 0 ? 0 : 1)
