import SwiftUI

@available(iOS 15.0, *)
struct KaraokeLyricsView: View {
    var onDismiss: () -> Void
    @StateObject private var model: KaraokeLyricsViewModel
    @ObservedObject private var bilingualUI = BilingualLyricsCoordinator.shared.uiState
    @State private var showTranslationSheet = false
    private let options = UserDefaults.karaokeOptions

    init(trackId: String?, lyrics: KaraokeLyricsDto, onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        _model = StateObject(wrappedValue: KaraokeLyricsViewModel(trackId: trackId, lyrics: lyrics, onNoLyrics: onDismiss))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                if KaraokeGlass.isEnabled {
                    KaraokeGlassBackground().ignoresSafeArea()
                } else {
                    KaraokeBackgroundView(trackId: model.trackId)
                }
                if let lyrics = model.lyrics {
                    content(lyrics: lyrics, layouts: model.layouts, screenWidth: geo.size.width)
                        // A new song starts from its own scroll position and state.
                        .id(model.trackId)
                }
                topBarControls
                if model.lyrics != nil, UserDefaults.lyricsTimingEnabled {
                    timingOffsetControls
                }
            }
        }
        .preferredColorScheme(.dark)
        .bilingualAppleTranslationBridge()
        .sheet(isPresented: $showTranslationSheet) {
            BilingualControlSheetView(trackId: model.trackId) {
                showTranslationSheet = false
            }
            .bilingualGlassSheetPresentation(compact: bilingualUI.playbackSheetStyle == .compact)
        }
    }

    private func displayedLineIndices(in lyrics: KaraokeLyricsDto) -> [Int] {
        if bilingualUI.displayMode == .translationOnly && lyrics.hasTranslations {
            return lyrics.translatedLineIndices
        }
        return Array(lyrics.lines.indices)
    }

    private func content(lyrics: KaraokeLyricsDto, layouts: [KaraokeLineLayout], screenWidth: CGFloat) -> some View {
        let visibleIndices = displayedLineIndices(in: lyrics)
        return TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { _ in
            // The user's timing correction shifts the position this view compares line timestamps against,
            // instead of rewriting the stored lyrics: a positive offset therefore shows every line later.
            let currentMs = KaraokePlaybackTracker.shared.currentPositionMs() - model.timingOffsetMs

            KaraokeScrollingLines(
                lyrics: lyrics,
                layouts: layouts,
                visibleIndices: visibleIndices,
                options: options,
                displayMode: bilingualUI.displayMode,
                currentMs: currentMs,
                activeLineIndex: activeLineIndex(in: lyrics, visibleIndices: visibleIndices, at: currentMs),
                screenWidth: screenWidth
            )
        }
    }

    private func activeLineIndex(in lyrics: KaraokeLyricsDto, visibleIndices: [Int], at currentMs: Int) -> Int? {
        guard !visibleIndices.isEmpty, !lyrics.isUnsyncedDisplay else { return nil }
        for index in visibleIndices.reversed() where !lyrics.lines[index].isBackground {
            if currentMs >= lyrics.lines[index].startMs {
                return index
            }
        }
        return nil
    }

    private var topBarControls: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center) {
                translationControlButton
                Spacer()
                closeButton
            }
            .padding(.top, 50)
            .padding(.horizontal, 20)

            BilingualStatusPillView()
        }
    }

    private var translationControlButton: some View {
        Button {
            showTranslationSheet = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: bilingualUI.displayMode == .originalOnly ? "text.alignleft" : "character.book.closed")
                    .font(.system(size: 14, weight: .semibold))
                Text(bilingualUI.displayMode.displayName)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(.white.opacity(0.92))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(topCapsuleBackground)
        }
    }

    /// Per-track lyrics timing correction: step the current song's lyrics ±0.1 s at a time while watching
    /// them, or clear the song's own value. The label shows the correction in effect (global + this track's).
    @ViewBuilder private var timingOffsetControls: some View {
        if model.trackId != nil {
            VStack {
                Spacer()

                HStack(spacing: 14) {
                    Button { model.adjustTimingOffset(by: -100) } label: {
                        Text("−0.1s")
                    }

                    Text(LyricsTimingOffsets.format(model.timingOffsetMs))
                        .frame(minWidth: 52)

                    Button { model.adjustTimingOffset(by: 100) } label: {
                        Text("+0.1s")
                    }

                    if model.trackTimingOffsetMs != 0 {
                        Button { model.resetTimingOffset() } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Capsule().fill(Color.white.opacity(0.12)))
                .padding(.bottom, 34)
            }
        }
    }

    @ViewBuilder private var topCapsuleBackground: some View {
        if KaraokeGlass.isEnabled {
            KaraokeGlassCapsule()
        } else {
            Capsule().fill(Color.white.opacity(0.14))
        }
    }

    @ViewBuilder private var closeButtonBackground: some View {
        if KaraokeGlass.isEnabled {
            KaraokeGlassCapsule()
        } else {
            Circle().fill(Color.white.opacity(0.12))
        }
    }

    private var closeButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "chevron.down")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
                .padding(14)
                .background(closeButtonBackground)
        }
    }
}

@available(iOS 15.0, *)
private struct KaraokeScrollingLines: View {
    let lyrics: KaraokeLyricsDto
    let layouts: [KaraokeLineLayout]
    let visibleIndices: [Int]
    let options: KaraokeOptions
    let displayMode: BilingualDisplayMode
    let currentMs: Int
    let activeLineIndex: Int?
    let screenWidth: CGFloat

    private let horizontalPadding: CGFloat = 24

    private func lineMs(for index: Int) -> Int {
        if lyrics.isUnsyncedDisplay { return Int.max / 2 }
        if lyrics.lines.indices.contains(index), lyrics.lines[index].isBackground {
            let line = lyrics.lines[index]
            if currentMs >= line.startMs && currentMs <= line.endMs { return currentMs }
            return currentMs > line.endMs ? Int.max / 2 : -1
        }
        guard let active = activeLineIndex else { return -1 }
        if index == active || isStillSung(index) { return currentMs }
        return index < active ? Int.max / 2 : -1
    }

    /// A backing vocal, or a line that goes on after the next one starts (two singers).
    private func isStillSung(_ index: Int) -> Bool {
        if lyrics.isUnsyncedDisplay { return true }
        guard lyrics.lines.indices.contains(index) else { return false }
        let line = lyrics.lines[index]
        return currentMs >= line.startMs && (line.isBackground ? currentMs <= line.endMs : currentMs < line.endMs)
    }

    /// The sung line before the gap after `index`: backing vocals never become the active line.
    private func leadIndex(for index: Int) -> Int {
        lyrics.lines[...index].lastIndex { !$0.isBackground } ?? index
    }

    private func interlude(from start: Int, to end: Int, index: Int, lead: Int?, alignment: HorizontalAlignment) -> some View {
        KaraokeInterludeView(
            startMs: start,
            endMs: end,
            currentMs: currentMs >= start && currentMs < end ? currentMs : (currentMs >= end ? end : start),
            isActive: currentMs >= start && currentMs < end && activeLineIndex == lead,
            alignment: alignment
        )
        .id("gap\(index)")
        .padding(.horizontal, horizontalPadding)
    }

    var body: some View {
        let alignment = options.textAlignment.horizontalAlignment
        let duet = options.textAlignment == .duet && lyrics.lines.contains { $0.isOpposite }
        let flip: CGFloat = options.reversedDirection ? -1 : 1
        let unsynced = lyrics.isUnsyncedDisplay
        let isTranslationFiltered = displayMode == .translationOnly && lyrics.hasTranslations

        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                // Lazy: only the rows near the screen are built, instead of every line of the song.
                LazyVStack(alignment: alignment, spacing: 28) {
                    Spacer().frame(height: 100)

                    if !unsynced, let firstIndex = visibleIndices.first,
                       lyrics.lines[firstIndex].startMs >= KaraokeInterludeView.minimumGapMs {
                        interlude(from: 0, to: lyrics.lines[firstIndex].startMs, index: -1, lead: nil, alignment: alignment)
                    }

                    ForEach(Array(visibleIndices.enumerated()), id: \.element) { pos, index in
                        if layouts.indices.contains(index) {
                            KaraokeLineView(
                                layout: layouts[index],
                                // Only the line being sung needs the live position.
                                currentMs: lineMs(for: index),
                                isActiveLine: unsynced || index == activeLineIndex || isStillSung(index),
                                availableWidth: max(0, screenWidth - horizontalPadding * 2),
                                alignment: duet && !isTranslationFiltered
                                    ? (lyrics.lines[index].isOpposite ? .trailing : .leading)
                                    : alignment,
                                isBackground: lyrics.lines[index].isBackground,
                                blursInactive: !unsynced,
                                translation: lyrics.lines[index].translation,
                                displayMode: displayMode
                            )
                            .id(index)
                            .padding(.horizontal, horizontalPadding)
                            .scaleEffect(x: 1, y: flip)

                            if !unsynced, pos + 1 < visibleIndices.count {
                                let nextIndex = visibleIndices[pos + 1]
                                let lead = isTranslationFiltered ? index : leadIndex(for: index)
                                let gapStart = isTranslationFiltered
                                    ? lyrics.lines[index].endMs
                                    : (lyrics.lines[lead...index].map(\.endMs).max() ?? lyrics.lines[index].endMs)
                                let gapEnd = lyrics.lines[nextIndex].startMs
                                if gapEnd - gapStart >= KaraokeInterludeView.minimumGapMs {
                                    interlude(from: gapStart, to: gapEnd, index: index, lead: lead, alignment: alignment)
                                }
                            }
                        }
                    }

                    KaraokeCreditsFooterView(lyrics: lyrics)
                        .scaleEffect(x: 1, y: flip)

                    Spacer().frame(height: 200)
                }
                .frame(maxWidth: .infinity)
            }
            .onAppear {
                guard let activeLineIndex = activeLineIndex, activeLineIndex < lyrics.lines.count else { return }
                proxy.scrollTo(activeLineIndex, anchor: UnitPoint(x: 0.5, y: 0.38))
            }
            .onChange(of: activeLineIndex) { newIndex in
                // No active line: the song went back to its intro, so show its beginning.
                guard let target = newIndex ?? visibleIndices.first, target < lyrics.lines.count else { return }
                // Single-curve stand-in for SpicyLyrics' overshoot scroll.
                withAnimation(.timingCurve(0.3, 1.4, 0.7, 1.0, duration: 0.8)) {
                    proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.38))
                }
            }
            .onChange(of: screenWidth) { _ in
                // Rotated: the lines wrap differently, so the active one is somewhere else.
                guard let activeLineIndex = activeLineIndex, activeLineIndex < lyrics.lines.count else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo(activeLineIndex, anchor: UnitPoint(x: 0.5, y: 0.38))
                }
            }
            // Flip the list and counter-flip rows; y-only so leading/trailing alignment isn't mirrored.
            .scaleEffect(x: 1, y: flip)
        }
        .environment(\.layoutDirection, lyrics.isRTL ? .rightToLeft : .leftToRight)
    }
}
