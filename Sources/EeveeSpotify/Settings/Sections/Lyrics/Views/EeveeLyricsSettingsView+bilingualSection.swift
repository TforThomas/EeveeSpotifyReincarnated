import SwiftUI

extension EeveeLyricsSettingsView {
    @ViewBuilder func bilingualLyricsSection() -> some View {
        let enabledBinding = Binding<Bool>(
            get: { bilingualOptions.effectiveDisplayMode != .originalOnly },
            set: { isOn in
                var updated = bilingualOptions
                if isOn {
                    let targetMode: BilingualDisplayMode = updated.displayMode == .originalOnly ? .bilingual : updated.displayMode
                    updated.setDisplayMode(targetMode)
                } else {
                    updated.setDisplayMode(.originalOnly)
                }
                bilingualOptions = updated
            }
        )

        let displayModeBinding = Binding<BilingualDisplayMode>(
            get: { bilingualOptions.effectiveDisplayMode },
            set: { newMode in
                var updated = bilingualOptions
                updated.setDisplayMode(newMode)
                bilingualOptions = updated
            }
        )

        let translationSources: [BilingualTranslationSourcePreference] = {
            if #available(iOS 18.0, *) {
                return BilingualTranslationSourcePreference.allCases
            }
            return BilingualTranslationSourcePreference.allCases.filter { $0 != .appleTranslate }
        }()

        Section {
            Toggle(
                "bilingual_enabled".localized,
                isOn: enabledBinding
            )

            Picker("bilingual_display_mode".localized, selection: displayModeBinding) {
                ForEach(BilingualDisplayMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Picker("bilingual_playback_sheet_style".localized, selection: $bilingualOptions.playbackSheetStyle) {
                ForEach(BilingualPlaybackSheetStyle.allCases, id: \.self) { style in
                    Text(style.displayName).tag(style)
                }
            }

            if bilingualOptions.effectiveDisplayMode != .originalOnly {
                Picker("bilingual_target_language".localized, selection: $bilingualOptions.targetLanguage) {
                    ForEach(BilingualTargetLanguage.allCases, id: \.self) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }

                Picker("bilingual_preferred_translation_source".localized, selection: $bilingualOptions.preferredTranslationSource) {
                    ForEach(translationSources, id: \.self) { source in
                        Text(source.displayName).tag(source)
                    }
                }

                Toggle(
                    "bilingual_cross_source".localized,
                    isOn: $bilingualOptions.crossSourceLookup
                )

                if #available(iOS 18.0, *) {
                    Toggle(
                        "bilingual_system_fallback".localized,
                        isOn: $bilingualOptions.systemTranslationFallback
                    )
                }

                Toggle(
                    "bilingual_show_custom_view".localized,
                    isOn: $bilingualOptions.showInCustomView
                )

                Picker("bilingual_native_mode".localized, selection: $bilingualOptions.nativeDisplayMode) {
                    ForEach(BilingualNativeDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Toggle(
                    "bilingual_show_attribution".localized,
                    isOn: $bilingualOptions.showSourceAttribution
                )

                Picker("bilingual_cache_limit".localized, selection: $bilingualOptions.cacheLimit) {
                    ForEach(BilingualCacheLimit.allCases, id: \.self) { limit in
                        Text(limit.displayName).tag(limit)
                    }
                }

                Picker("bilingual_prefetch_count_title".localized, selection: $bilingualOptions.prefetchCount) {
                    ForEach(BilingualPrefetchCount.allCases, id: \.self) { count in
                        Text(count.displayName).tag(count)
                    }
                }

                Toggle(
                    "bilingual_offline_download_translations".localized,
                    isOn: $offlineLyricsTranslationEnabled
                )

                Button {
                    BilingualTranslationCache.shared.clearAll()
                    BilingualLyricsCoordinator.shared.invalidateForSettingsChange()
                    bilingualCacheCount = 0
                    bilingualCacheBytes = 0
                } label: {
                    HStack {
                        Text("bilingual_clear_cache".localized)
                            .foregroundColor(.red)
                        Spacer()
                        Text(formattedBilingualCacheSummary)
                            .foregroundColor(.gray)
                    }
                }
            }
        } header: {
            Text("bilingual_section".localized)
        } footer: {
            Text("bilingual_section_footer".localized)
        }
    }

    private var formattedBilingualCacheSummary: String {
        let countText = String(format: "bilingual_cache_count_format".localized, bilingualCacheCount)
        guard bilingualCacheBytes > 0 else { return countText }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(bilingualCacheBytes), countStyle: .file)
        return "\(countText) · \(sizeText)"
    }
}
