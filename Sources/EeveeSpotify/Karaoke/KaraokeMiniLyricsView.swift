import SwiftUI

/// Compact word-synced lyrics shown in place of Spotify's lyrics card
/// under the player
@available(iOS 15.0, *)
struct KaraokeMiniLyricsView: View {
    private final class LayoutCache {
        var trackId: String?
        var written = -1
        var layouts: [KaraokeLineLayout] = []
    }

    @State private var cache = LayoutCache()

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { _ in
                    content(width: geo.size.width)
                }
                BilingualStatusPillView(compact: true, interactive: false)
                    .padding(.top, 6)
                    .padding(.trailing, 10)
            }
        }
        .bilingualAppleTranslationBridge()
    }

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        // Read before the lyrics, so lyrics stored in between are picked up on the next frame.
        let written = KaraokeLyricsStore.shared.mark()
        let displayMode = UserDefaults.bilingualLyricsOptions.effectiveDisplayMode
        if let trackId = KaraokePlaybackTracker.shared.currentTrackId(),
           let lyrics = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId),
           !lyrics.lines.isEmpty {
            let layouts = layouts(for: trackId, lyrics: lyrics, written: written)
            let offset = UserDefaults.lyricsTimingEnabled
                ? UserDefaults.lyricsTimingOffsets.effectiveMs(forTrackId: trackId) : 0
            let currentMs = KaraokePlaybackTracker.shared.currentPositionMs() - offset
            let unsynced = lyrics.isUnsyncedDisplay
            let candidateIndices: [Int] = (displayMode == .translationOnly && lyrics.hasTranslations)
                ? lyrics.translatedLineIndices
                : lyrics.lines.indices.filter { !lyrics.lines[$0].isBackground }
            let active = unsynced ? nil : candidateIndices.last { currentMs >= lyrics.lines[$0].startMs }
            let firstPos = active.flatMap { candidateIndices.firstIndex(of: $0) } ?? 0
            let shown = candidateIndices.dropFirst(firstPos).prefix(8)
            let padding: CGFloat = 16
            let scale: CGFloat = 0.74
            let lineWidth = max(0, width - padding * 2) / scale

            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(shown), id: \.self) { index in
                    KaraokeLineView(
                        layout: layouts[index],
                        currentMs: unsynced ? Int.max / 2 : (index == active ? currentMs : -1),
                        isActiveLine: unsynced || index == active,
                        availableWidth: lineWidth,
                        alignment: .leading,
                        blursInactive: false,
                        translation: lyrics.lines[index].translation,
                        isMini: true,
                        displayMode: displayMode
                    )
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)
                    ))
                }
            }
            .frame(width: lineWidth, alignment: .leading)
            .scaleEffect(scale, anchor: .topLeading)
            .padding(.horizontal, padding)
            .padding(.top, 8)
            .frame(width: width, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .top)
            .animation(.spring(response: 0.5, dampingFraction: 0.9), value: firstPos)
            .clipped()
            .environment(\.layoutDirection, lyrics.isRTL ? .rightToLeft : .leftToRight)
        } else {
            Color.clear
        }
    }

    private func layouts(for trackId: String, lyrics: KaraokeLyricsDto, written: Int) -> [KaraokeLineLayout] {
        // Better lyrics for the same song often have the same number of lines.
        if cache.trackId == trackId, cache.written == written, cache.layouts.count == lyrics.lines.count {
            return cache.layouts
        }
        let songIsRTL = lyrics.isRTL
        let built = lyrics.lines.map { line in
            KaraokeLineLayout(words: line.words, isRTL: line.strongDirection.map { $0 == .rightToLeft } ?? songIsRTL)
        }
        cache.trackId = trackId
        cache.written = written
        cache.layouts = built
        return built
    }
}

@available(iOS 15.0, *)
struct KaraokeMiniBackdrop: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            KaraokeBackgroundView(trackId: KaraokePlaybackTracker.shared.currentTrackId())
        }
    }
}
