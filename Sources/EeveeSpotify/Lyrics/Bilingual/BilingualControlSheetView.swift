import SwiftUI
import UIKit

/// Interactive bottom sheet used both as the replacement for Spotify's native "Translate lyrics"
/// picker and as the translation/source control sheet in Eevee's custom Karaoke lyrics view.
/// - Matches EeveeSpotify's Liquid Glass aesthetic when Liquid Glass is enabled, and adapts cleanly
///   to native dark styling when Liquid Glass is disabled.
/// - Respects the user's playback sheet complexity preference (`compact` vs `full`).
@available(iOS 15.0, *)
struct BilingualControlSheetView: View {
    var trackId: String? = nil
    var onDismiss: () -> Void

    @ObservedObject private var uiState = BilingualLyricsCoordinator.shared.uiState
    @State private var persistAsDefault = false
    @State private var expandedCompactOverrides = false

    private let accentGreen = Color(red: 0.11, green: 0.73, blue: 0.33)
    private let accentGreenUI = UIColor(red: 0.11, green: 0.73, blue: 0.33, alpha: 0.42)
    private let nonGlassBackground = Color(red: 0.10, green: 0.10, blue: 0.11)
    private let nonGlassCardBackground = Color.white.opacity(0.08)

    private var isGlass: Bool { BilingualGlassStyle.isEnabled }
    private var showFullControls: Bool {
        uiState.playbackSheetStyle == .full || expandedCompactOverrides
    }

    private var effectiveTrackId: String? {
        if let trackId, !trackId.isEmpty { return trackId }
        return KaraokePlaybackTracker.shared.currentTrackId()
    }

    private var currentLyrics: KaraokeLyricsDto? {
        _ = uiState.revision
        guard let tid = effectiveTrackId else { return nil }
        return KaraokeLyricsStore.shared.lyrics(forTrackId: tid)
    }

    private var activeLyricsSourceLabel: String {
        if let tid = effectiveTrackId, let manual = uiState.activeManualLyricsSource[tid] {
            return manual.description
        }
        if let provider = currentLyrics?.providerName, !provider.isEmpty {
            return provider
        }
        return UserDefaults.lyricsSource.description
    }

    private var activeTranslationLabel: String {
        if let lyrics = currentLyrics, lyrics.hasTranslations {
            if let provider = lyrics.translationProviderName, !provider.isEmpty {
                return provider
            }
            if lyrics.translationOrigin == .machine {
                return "bilingual_tr_source_apple".localized
            }
            return "bilingual_tr_source_auto".localized
        }
        return "bilingual_sheet_no_translation_yet".localized
    }

    private var selectedTranslationPref: BilingualTranslationSourcePreference {
        if let tid = effectiveTrackId, let manual = uiState.activeManualTranslationSource[tid] {
            return manual
        }
        return uiState.preferredTranslationSource
    }

    private var selectedLyricsSource: LyricsSource? {
        guard let tid = effectiveTrackId else { return nil }
        return uiState.activeManualLyricsSource[tid]
    }

    var body: some View {
        ZStack {
            if isGlass {
                BilingualGlassSheetBackdrop()
                    .ignoresSafeArea()
            } else {
                nonGlassBackground
                    .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 18)
                    .padding(.top, 18)
                    .padding(.bottom, 12)

                Divider()
                    .background(Color.white.opacity(isGlass ? 0.16 : 0.12))

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        if uiState.status != .idle {
                            HStack {
                                Spacer()
                                BilingualStatusPillView(compact: true, interactive: false)
                                Spacer()
                            }
                            .padding(.top, 2)
                        }

                        displayModeSection

                        if showFullControls {
                            translationSourceSection
                            lyricsSourceSection
                            languageAndPersistenceSection
                        } else {
                            expandSourcesButton
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("bilingual_sheet_title".localized)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
                Text(String(format: "bilingual_sheet_subtitle".localized, activeLyricsSourceLabel, activeTranslationLabel))
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(.white.opacity(0.68))
                    .lineLimit(1)
            }

            Spacer()

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 32, height: 32)
                    .background(closeButtonBackground)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var closeButtonBackground: some View {
        if isGlass {
            BilingualGlassSurface(isCapsule: true)
        } else {
            Circle().fill(Color.white.opacity(0.14))
        }
    }

    // MARK: - Display Mode (仅歌词 / 双语 / 仅译文)

    private var displayModeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("bilingual_sheet_display_mode".localized)

            HStack(spacing: 10) {
                displayModeCard(mode: .originalOnly, icon: "text.alignleft")
                displayModeCard(mode: .bilingual, icon: "character.book.closed")
                displayModeCard(mode: .translationOnly, icon: "globe")
            }
        }
    }

    private func displayModeCard(mode: BilingualDisplayMode, icon: String) -> some View {
        let selected = uiState.displayMode == mode
        return Button {
            BilingualLyricsCoordinator.shared.setDisplayMode(mode, forTrackId: effectiveTrackId)
        } label: {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                Text(mode.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundColor(selected ? (isGlass ? .white : .black) : .white.opacity(0.92))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(cardSurface(cornerRadius: 14, isSelected: selected))
        }
        .buttonStyle(.plain)
    }

    private var expandSourcesButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) {
                expandedCompactOverrides = true
            }
        } label: {
            HStack {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                Text("bilingual_sheet_more_sources".localized)
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.65))
            }
            .foregroundColor(.white.opacity(0.9))
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(cardSurface(cornerRadius: 14, isSelected: false))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Translation Source Selection

    private var translationSourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("bilingual_sheet_translation_source".localized)
                Spacer()
                Text(activeTranslationLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(accentGreen)
                    .lineLimit(1)
            }

            let columns = [GridItem(.adaptive(minimum: 112), spacing: 8)]
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(availableTranslationSources, id: \.self) { pref in
                    let isSelected = selectedTranslationPref == pref
                    sourceChip(
                        title: pref.displayName,
                        isSelected: isSelected
                    ) {
                        guard let tid = effectiveTrackId else { return }
                        let persist = persistAsDefault
                        if pref == .appleTranslate {
                            onDismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                BilingualLyricsCoordinator.shared.selectManualTranslationSource(
                                    pref,
                                    forTrackId: tid,
                                    persistAsDefault: persist
                                )
                            }
                        } else {
                            BilingualLyricsCoordinator.shared.selectManualTranslationSource(
                                pref,
                                forTrackId: tid,
                                persistAsDefault: persist
                            )
                        }
                    }
                }
            }
        }
    }

    private var availableTranslationSources: [BilingualTranslationSourcePreference] {
        if #available(iOS 18.0, *) {
            return BilingualTranslationSourcePreference.allCases
        }
        return BilingualTranslationSourcePreference.allCases.filter { $0 != .appleTranslate }
    }

    // MARK: - Lyrics Source Selection

    private var lyricsSourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("bilingual_sheet_lyrics_source".localized)
                Spacer()
                Text(activeLyricsSourceLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)
            }

            let columns = [GridItem(.adaptive(minimum: 102), spacing: 8)]
            LazyVGrid(columns: columns, spacing: 8) {
                sourceChip(
                    title: "bilingual_source_auto".localized,
                    isSelected: selectedLyricsSource == nil
                ) {
                    guard let tid = effectiveTrackId else { return }
                    BilingualLyricsCoordinator.shared.selectManualLyricsSource(
                        nil,
                        forTrackId: tid,
                        persistAsDefault: persistAsDefault
                    )
                }

                ForEach(LyricsSource.allCases, id: \.self) { source in
                    sourceChip(
                        title: source.description,
                        isSelected: selectedLyricsSource == source
                    ) {
                        guard let tid = effectiveTrackId else { return }
                        BilingualLyricsCoordinator.shared.selectManualLyricsSource(
                            source,
                            forTrackId: tid,
                            persistAsDefault: persistAsDefault
                        )
                    }
                }
            }
        }
    }

    // MARK: - Target Language & Default Persistence

    private var languageAndPersistenceSection: some View {
        VStack(spacing: 10) {
            HStack {
                Text("bilingual_target_language".localized)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                Spacer()
                Menu {
                    ForEach(BilingualTargetLanguage.allCases, id: \.self) { lang in
                        Button {
                            BilingualLyricsCoordinator.shared.setTargetLanguage(lang, forTrackId: effectiveTrackId)
                        } label: {
                            if uiState.targetLanguage == lang {
                                Label(lang.displayName, systemImage: "checkmark")
                            } else {
                                Text(lang.displayName)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(uiState.targetLanguage.displayName)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(accentGreen)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(accentGreen.opacity(0.85))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Group {
                            if isGlass {
                                BilingualGlassSurface(isCapsule: true)
                            } else {
                                Capsule().fill(Color.white.opacity(0.08))
                            }
                        }
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(cardSurface(cornerRadius: 14, isSelected: false))

            Toggle(isOn: $persistAsDefault) {
                Text("bilingual_sheet_persist_default".localized)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
            }
            .tint(accentGreen)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(cardSurface(cornerRadius: 14, isSelected: false))
        }
    }

    // MARK: - Surface & Chip Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white.opacity(0.72))
            .textCase(nil)
    }

    @ViewBuilder
    private func cardSurface(cornerRadius: CGFloat, isSelected: Bool) -> some View {
        if isGlass {
            BilingualGlassSurface(
                cornerRadius: cornerRadius,
                isCapsule: false,
                tint: isSelected ? accentGreenUI : nil
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? accentGreen.opacity(0.75) : Color.white.opacity(0.14),
                        lineWidth: isSelected ? 1.2 : 0.75
                    )
            )
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(isSelected ? accentGreen : nonGlassCardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(isSelected ? accentGreen : Color.white.opacity(0.10), lineWidth: 1)
                )
        }
    }

    private func sourceChip(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .bold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .foregroundColor(isSelected ? (isGlass ? .white : .black) : .white.opacity(0.92))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(cardSurface(cornerRadius: 12, isSelected: isSelected))
        }
        .buttonStyle(.plain)
    }
}
