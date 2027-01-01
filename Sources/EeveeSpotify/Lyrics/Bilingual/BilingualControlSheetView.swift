import SwiftUI

/// Interactive bottom sheet used both as the replacement for Spotify's native "Translate lyrics"
/// picker and as the translation/source control sheet in Eevee's custom Karaoke lyrics view.
@available(iOS 15.0, *)
struct BilingualControlSheetView: View {
    var trackId: String? = nil
    var onDismiss: () -> Void

    @ObservedObject private var uiState = BilingualLyricsCoordinator.shared.uiState
    @State private var persistAsDefault = false

    private let accentGreen = Color(red: 0.11, green: 0.73, blue: 0.33)
    private let sheetBackground = Color(red: 0.10, green: 0.10, blue: 0.11)
    private let cardBackground = Color.white.opacity(0.08)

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
        let configured = UserDefaults.lyricsSource
        return configured.description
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
            sheetBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 12)

                Divider()
                    .background(Color.white.opacity(0.12))

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        if uiState.status != .idle {
                            HStack {
                                Spacer()
                                BilingualStatusPillView()
                                Spacer()
                            }
                            .padding(.top, 2)
                        }

                        displayModeSection
                        translationSourceSection
                        lyricsSourceSection
                        languageAndPersistenceSection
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
                    .foregroundColor(.white.opacity(0.62))
                    .lineLimit(1)
            }

            Spacer()

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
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
            .foregroundColor(selected ? .black : .white.opacity(0.92))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? accentGreen : cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? accentGreen : Color.white.opacity(0.10), lineWidth: 1)
            )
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
                    .font(.system(size: 12, weight: .medium))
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
                    .foregroundColor(.white.opacity(0.7))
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
                    .foregroundColor(.white.opacity(0.9))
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
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardBackground))

            Toggle(isOn: $persistAsDefault) {
                Text("bilingual_sheet_persist_default".localized)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
            }
            .tint(accentGreen)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardBackground))
        }
    }

    // MARK: - Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white.opacity(0.68))
            .textCase(nil)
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
            .foregroundColor(isSelected ? .black : .white.opacity(0.9))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? accentGreen : cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? accentGreen : Color.white.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
