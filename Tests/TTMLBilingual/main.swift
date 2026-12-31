import Foundation

enum LyricsDownloadHTTP {
    static var isDownloading = false
    static var downloadedKaraoke: KaraokeLyricsDto? = nil
}

final class KaraokeLyricsStore {
    static let shared = KaraokeLyricsStore()
    func recordParsed(trackId: String, lyrics: KaraokeLyricsDto) {}
}

var failures = 0
func check(_ condition: Bool, _ message: String) {
    if condition {
        print("ok  ", message)
    } else {
        print("FAIL", message)
        failures += 1
    }
}

// 1. Inline AMLL TTML translation (<span ttm:role="x-translation" xml:lang="zh-CN">)
let amllTtml = """
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
<body><div>
<p begin="0:01.000" end="0:03.000" ttm:agent="v1">
  <span begin="0:01.000" end="0:02.000">Hello</span> <span begin="0:02.000" end="0:03.000">world</span>
  <span ttm:role="x-translation" xml:lang="zh-CN">你好世界</span>
  <span ttm:role="x-roman">he lo wor ld</span>
</p>
<p begin="0:04.000" end="0:06.000" ttm:agent="v2">
  <span begin="0:04.000" end="0:05.000">Good</span> <span begin="0:05.000" end="0:06.000">night</span>
  <span ttm:role="x-bg"><span begin="0:05.200" end="0:05.800">(ooh)</span></span>
  <span ttm:role="x-translation" xml:lang="zh-CN">晚安</span>
</p>
</div></body></tt>
"""

guard let parsedAmll = TTMLWordParser.parse(amllTtml) else {
    fatalError("AMLL TTML failed to parse")
}
check(parsedAmll.count == 3, "parsed 2 lead lines + 1 background line")
check(parsedAmll[0].text == "Hello world", "line 0 text excludes translation and romanization")
check(parsedAmll[1].text == "Good night", "line 1 text excludes translation")
check(parsedAmll[0].translations["zh-CN"] == "你好世界", "captured inline zh-CN translation for line 0")
check(parsedAmll[1].translations["zh-CN"] == "晚安", "captured inline zh-CN translation for line 1")

let amllTr = TTMLLyricsMapping.translation(from: parsedAmll, preferredLanguage: "zh-Hans")
check(amllTr?.languageCode == "zh-Hans", "resolved canonical language zh-Hans: \(String(describing: amllTr?.languageCode))")
check(amllTr?.lines == ["你好世界", "晚安"], "extracted translation lines in order")

let amllKaraoke = TTMLLyricsMapping.karaoke(
    from: parsedAmll,
    providerName: "AMLL TTML DB",
    providerUrl: nil,
    uploaderName: nil,
    uploaderUrl: nil,
    translation: amllTr
)
check(amllKaraoke?.lines.count == 3, "karaoke kept all 3 lines including background")
check(amllKaraoke?.lines[0].translation == "你好世界", "karaoke line 0 carries translation")
check(amllKaraoke?.lines[1].translation == "晚安", "karaoke line 1 carries translation")
check(amllKaraoke?.lines[2].translation == nil && amllKaraoke?.lines[2].isBackground == true,
      "background vocal line has no translation attached")
check(amllKaraoke?.translationOrigin == .provider && amllKaraoke?.translationProviderName == "AMLL TTML DB",
      "karaoke carries provider translation attribution")

// 2. Head-level multi-language <translations> block selects target language cleanly
let headTtml = """
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
<head><metadata><iTunesMetadata><translations>
  <translation xml:lang="en">
    <text for="L1">Dreaming of you</text>
    <text for="L2">Under the stars</text>
  </translation>
  <translation xml:lang="zh-Hans">
    <text for="L1">梦见了你</text>
    <text for="L2">在星空之下</text>
  </translation>
</translations></iTunesMetadata></metadata></head>
<body><div>
  <p begin="0:01.000" end="0:03.000" itunes:key="L1"><span begin="0:01.000" end="0:02.000">君を</span><span begin="0:02.000" end="0:03.000">夢見る</span></p>
  <p begin="0:04.000" end="0:06.000" itunes:key="L2"><span begin="0:04.000" end="0:05.000">星空の</span><span begin="0:05.000" end="0:06.000">下で</span></p>
</div></body></tt>
"""

guard let parsedHead = TTMLWordParser.parse(headTtml) else {
    fatalError("Head-translations TTML failed to parse")
}
let zhSelected = TTMLLyricsMapping.translation(from: parsedHead, preferredLanguage: "zh-Hans")
let enSelected = TTMLLyricsMapping.translation(from: parsedHead, preferredLanguage: "en")
check(zhSelected?.lines == ["梦见了你", "在星空之下"] && zhSelected?.languageCode == "zh-Hans",
      "head TTML selects zh-Hans when target is zh-Hans")
check(enSelected?.lines == ["Dreaming of you", "Under the stars"] && enSelected?.languageCode == "en",
      "head TTML selects en when target is en")

print(failures == 0 ? "TTMLBilingual: all checks passed" : "TTMLBilingual: \(failures) failed")
exit(failures == 0 ? 0 : 1)
